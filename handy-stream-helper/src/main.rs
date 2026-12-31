//! Isolated, reusable transcribe.cpp worker for native Lillo dictation.
use serde::{Deserialize, Serialize};
use std::io::{self, BufRead, Write};
use transcribe_cpp::{Model, RunOptions, StreamOptions};

#[derive(Deserialize)]
#[serde(tag = "operation", rename_all = "snake_case")]
enum Request {
    Begin,
    Feed { samples: Vec<f32> },
    Finalize,
    Cancel,
    Close,
}

#[derive(Serialize)]
struct Reply<'a> {
    event: &'a str,
    text: &'a str,
    samples: usize,
}

fn reply(out: &mut impl Write, event: &str, text: &str, samples: usize) -> io::Result<()> {
    serde_json::to_writer(&mut *out, &Reply { event, text, samples })?;
    writeln!(out)?;
    out.flush()
}

fn run() -> Result<(), Box<dyn std::error::Error>> {
    let path = std::env::args_os().nth(1).ok_or("missing model path")?;
    // Preserve protocol stdout while native libraries write diagnostics to stderr.
    let fd = unsafe { libc::dup(libc::STDOUT_FILENO) };
    if fd < 0 || unsafe { libc::dup2(libc::STDERR_FILENO, libc::STDOUT_FILENO) } < 0 {
        return Err(io::Error::last_os_error().into());
    }
    use std::os::fd::FromRawFd;
    let mut out = unsafe { std::fs::File::from_raw_fd(fd) };
    transcribe_cpp::init_backends_default()?;
    let model = Model::load(path)?;
    if !model.capabilities()?.supports_streaming { return Err("model does not support streaming".into()); }
    let mut session = model.session()?;
    reply(&mut out, "ready", "", 0)?;
    let mut input = io::stdin().lock();
    while let Some(request) = read_request(&mut input)? {
        match request {
            Request::Close => return Ok(()),
            Request::Begin => {},
            _ => return Err("no active stream".into()),
        }
        let mut stream = session.stream(&RunOptions::default(), &StreamOptions::default())?;
        let mut received = 0;
        reply(&mut out, "begun", "", 0)?;
        while let Some(request) = read_request(&mut input)? {
        match request {
            Request::Feed { samples } => {
                if samples.is_empty() || samples.len() > 32_000 || samples.iter().any(|v| !v.is_finite()) {
                    return Err("invalid audio frame".into());
                }
                let update = stream.feed(&samples)?;
                received += samples.len();
                if update.committed_changed || update.tentative_changed {
                    reply(&mut out, "partial", &stream.text().full, received)?;
                } else {
                    reply(&mut out, "fed", "", received)?;
                }
            }
            Request::Finalize => {
                stream.finalize()?;
                reply(&mut out, "final", &stream.text().full, received)?;
                break;
            }
            Request::Cancel => { stream.reset(); reply(&mut out, "cancelled", "", received)?; break; }
            Request::Close => return Ok(()),
            Request::Begin => return Err("stream already active".into()),
        }
        }
    }
    Ok(())
}

fn read_request(input: &mut impl BufRead) -> Result<Option<Request>, Box<dyn std::error::Error>> {
    use std::io::Read;
    let mut line = Vec::new();
    let n = input.take(1_000_001).read_until(b'\n', &mut line)?;
    if n == 0 { return Ok(None); }
    if n > 1_000_000 || line.last() != Some(&b'\n') { return Err("invalid request frame".into()); }
    Ok(Some(serde_json::from_slice(&line)?))
}

fn main() {
    if let Err(error) = run() { eprintln!("stream worker: {error}"); std::process::exit(1); }
}
