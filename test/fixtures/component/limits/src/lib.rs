// Built for wasm32-unknown-unknown with panic=abort, so a panic is a trap.
use std::sync::atomic::{AtomicU32, Ordering};

wit_bindgen::generate!({ world: "limits" });

static COUNTER: AtomicU32 = AtomicU32::new(0);

struct Limits;

impl Guest for Limits {
    fn spin(n: u64) -> u64 {
        let mut acc: u64 = 0;
        for i in 0..n {
            acc = core::hint::black_box(acc.wrapping_mul(31).wrapping_add(i));
        }
        acc
    }

    fn forever() {
        let mut i: u64 = 0;
        loop {
            i = core::hint::black_box(i.wrapping_add(1));
        }
    }

    fn grow(mib: u32) -> u32 {
        let mut block = vec![0u8; (mib as usize) * 1024 * 1024];
        for i in (0..block.len()).step_by(4096) {
            block[i] = 1;
        }
        core::hint::black_box(&block);
        core::arch::wasm32::memory_size(0) as u32
    }

    fn boom() {
        unreachable!("boom")
    }

    fn bump() -> u32 {
        COUNTER.fetch_add(1, Ordering::SeqCst) + 1
    }
}

export!(Limits);
