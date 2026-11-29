wit_bindgen::generate!({ world: "app", generate_all });

use wasi::filesystem::preopens::get_directories;
use wasi::filesystem::types::{OpenFlags, PathFlags, DescriptorFlags, DescriptorType, ErrorCode};
use wasi::io::streams::StreamError;

struct C;

fn root() -> wasi::filesystem::types::Descriptor {
    let mut dirs = get_directories();
    dirs.remove(0).0
}

impl Guest for C {
    fn cat(name: String) -> Vec<u8> {
        let f = root().open_at(PathFlags::empty(), &name, OpenFlags::empty(), DescriptorFlags::READ).unwrap();
        let mut out = Vec::new();
        let mut off = 0u64;
        loop {
            let (chunk, eof) = f.read(4096, off).unwrap();
            off += chunk.len() as u64;
            out.extend_from_slice(&chunk);
            if eof { break; }
        }
        out
    }
    fn present(name: String) -> bool {
        root().open_at(PathFlags::empty(), &name, OpenFlags::empty(), DescriptorFlags::READ).is_ok()
    }
    fn root_is_dir() -> bool {
        matches!(root().get_type(), Ok(DescriptorType::Directory))
    }
    fn size(name: String) -> u64 {
        let f = root().open_at(PathFlags::empty(), &name, OpenFlags::empty(), DescriptorFlags::READ).unwrap();
        f.stat().unwrap().size
    }
    fn entries() -> Vec<String> {
        let des = root().read_directory().unwrap();
        let mut names = Vec::new();
        while let Ok(Some(e)) = des.read_directory_entry() {
            names.push(e.name);
        }
        names
    }
    fn slurp(name: String) -> Vec<u8> {
        let f = root().open_at(PathFlags::empty(), &name, OpenFlags::empty(), DescriptorFlags::READ).unwrap();
        let s = f.read_via_stream(0).unwrap();
        let mut out = Vec::new();
        loop {
            match s.blocking_read(4096) {
                Ok(c) => out.extend_from_slice(&c),
                Err(_) => break,
            }
        }
        out
    }
    fn write_file(name: String, data: Vec<u8>) -> u64 {
        let flags = OpenFlags::CREATE | OpenFlags::TRUNCATE;
        let f = root().open_at(PathFlags::empty(), &name, flags, DescriptorFlags::WRITE).unwrap();
        f.write(&data, 0).unwrap()
    }
    fn make_dir(name: String) -> bool {
        root().create_directory_at(&name).is_ok()
    }
    fn remove(name: String) -> bool {
        root().unlink_file_at(&name).is_ok()
    }
    // The whole of `data` through one blocking-write-and-flush, at the start
    // or at the end of the file.
    fn stream_write(name: String, data: Vec<u8>, append: bool) -> String {
        let flags = if append { OpenFlags::CREATE } else { OpenFlags::CREATE | OpenFlags::TRUNCATE };
        let f = match root().open_at(PathFlags::empty(), &name, flags, DescriptorFlags::WRITE) {
            Ok(f) => f,
            Err(e) => return code(e),
        };
        let s = match if append { f.append_via_stream() } else { f.write_via_stream(0) } {
            Ok(s) => s,
            Err(e) => return code(e),
        };
        match s.blocking_write_and_flush(&data) {
            Ok(()) => "ok".to_string(),
            Err(StreamError::Closed) => "closed".to_string(),
            Err(StreamError::LastOperationFailed(_)) => "failed".to_string(),
        }
    }
    fn sync_file(name: String, data_only: bool) -> String {
        let flags = DescriptorFlags::READ | DescriptorFlags::WRITE;
        match root().open_at(PathFlags::empty(), &name, OpenFlags::CREATE, flags) {
            Ok(f) => unit(if data_only { f.sync_data() } else { f.sync() }),
            Err(e) => code(e),
        }
    }
    // The preopen itself for an empty name, else the directory beneath it.
    fn sync_dir(name: String, data_only: bool) -> String {
        let d = if name.is_empty() {
            root()
        } else {
            match root().open_at(PathFlags::empty(), &name, OpenFlags::DIRECTORY, DescriptorFlags::READ) {
                Ok(d) => d,
                Err(e) => return code(e),
            }
        };
        unit(if data_only { d.sync_data() } else { d.sync() })
    }
    // Bit 1 file-integrity-sync, 2 data-integrity-sync, 4 requested-write-sync.
    // "ok N" with the flags the descriptor reports, or the error code.
    fn open_with(name: String, sync_flags: u8) -> String {
        let mut flags = DescriptorFlags::READ | DescriptorFlags::WRITE;
        if sync_flags & 1 != 0 { flags |= DescriptorFlags::FILE_INTEGRITY_SYNC; }
        if sync_flags & 2 != 0 { flags |= DescriptorFlags::DATA_INTEGRITY_SYNC; }
        if sync_flags & 4 != 0 { flags |= DescriptorFlags::REQUESTED_WRITE_SYNC; }
        match root().open_at(PathFlags::empty(), &name, OpenFlags::CREATE, flags) {
            Ok(f) => match f.get_flags() {
                Ok(g) => format!("ok {}", g.bits()),
                Err(e) => code(e),
            },
            Err(e) => code(e),
        }
    }
}

fn code(e: ErrorCode) -> String {
    e.name().to_string()
}

fn unit(r: Result<(), ErrorCode>) -> String {
    match r {
        Ok(()) => "ok".to_string(),
        Err(e) => code(e),
    }
}

export!(C);
