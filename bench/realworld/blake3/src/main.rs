// BLAKE3 of standard input, as 64 hex digits: the measurement's hashing
// workload, built once scalar and once with 128-bit SIMD.
use std::io::Read;

fn main() {
    let mut input = Vec::new();
    std::io::stdin().read_to_end(&mut input).expect("read stdin");
    println!("{}", blake3::hash(&input).to_hex());
}
