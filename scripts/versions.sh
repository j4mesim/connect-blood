# The tools this repo is built and tested with. Sourced by the other scripts.
BLOOD_VERSION=0.0.19
BLOOD_SHA256=1ed9c1a22f26a5de04901a0cd2ac4e5dc86fc74dc1151231d30cc01f88a1b9c8
BUF_VERSION=1.61.0
BUF_SHA256=d82849eca790bacb5b8885a027f31bbfbfdf72b2d93bc82bda8cb2ca20e4faca
SUITE_VERSION=1.0.9
SUITE_SHA256=c29bea3bacd3c3432253dd93a0dac42314b51bc16de4b402d7b5b962af8a487f

tools=$root/target/tools
export PATH="$tools/blood:$tools/buf:$tools/suite:$HOME/.blood/bin:$PATH"

has_blood() { [[ $(blood --version 2>/dev/null) == "blood $BLOOD_VERSION "* ]]; }
has_buf() { [[ $(buf --version 2>/dev/null) == "$BUF_VERSION" ]]; }
has_suite() { [[ $(connectconformance --version 2>&1) == *"v$SUITE_VERSION"* ]]; }
