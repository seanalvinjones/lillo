# Streaming speech helper

A small Rust program that turns speech into text while you talk. The app starts it, sends it audio and reads the text back as JSON.

- `src/main.rs`, `Cargo.toml`, `Cargo.lock`: the program and its pinned dependencies.
- `models/index.md`: which speech model it uses and how to check the file.
- `licenses/`: licenses and credits for the engine and model.

Build it with `bash scripts/build-handy-stream-helper.sh` from the top of the repository. `scripts/build-app.sh` runs that for you and checks the model.
