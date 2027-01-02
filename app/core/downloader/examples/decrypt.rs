// ArchoeraMvsync
// Copyright (C) 2026 Archoera && BetaStudio2
// SPDX-License-Identifier: AGPL-3.0-or-later

use std::collections::HashMap;
use std::process::exit;

fn usage() -> ! {
    eprintln!("usage: decrypt <input> <output> [--qmc-ekey <k>]");
    exit(2);
}

fn main() {
    let args: Vec<String> = std::env::args().collect();
    if args.len() < 3 {
        usage();
    }
    let input = &args[1];
    let output = &args[2];
    let mut qmc_ekey: Option<String> = None;
    let mut i = 3;
    while i < args.len() {
        match args[i].as_str() {
            "--qmc-ekey" if i + 1 < args.len() => {
                qmc_ekey = Some(args[i + 1].clone());
                i += 2;
            }
            _ => usage(),
        }
    }

    let data = match std::fs::read(input) {
        Ok(d) => d,
        Err(e) => {
            eprintln!("read failed {input}: {e}");
            exit(1);
        }
    };

    let result = if archoera_downloader::qmc::is_musicex(&data) {
        match archoera_downloader::qmc::parse_musicex_tag(&data) {
            Ok(tag) => {
                let mut keys: HashMap<String, String> = HashMap::new();
                if let Some(k) = &qmc_ekey {
                    keys.insert(tag.media_file_name.clone(), k.clone());
                } else {
                    eprintln!("error occurred while performing part of the operation");
                    exit(1);
                }
                archoera_downloader::qmc::qmc_decrypt(&data, &keys)
            }
            Err(_) => {
                eprintln!("unrecognized container header or behavior");
                exit(1);
            }
        }
    } else {
        let ext = std::path::Path::new(input)
            .extension()
            .and_then(|e| e.to_str());
        archoera_downloader::decrypt::decrypt_container(&data, ext)
    };

    match result {
        Ok((plain, ext)) => {
            let out = if ext.is_empty() {
                output.to_string()
            } else {
                std::path::Path::new(output)
                    .with_extension(&ext)
                    .to_string_lossy()
                    .into_owned()
            };
            if let Err(e) = std::fs::write(&out, &plain) {
                eprintln!("write failed {out}: {e}");
                exit(1);
            }
            println!("decrypt done: {out} ({} bytes, ext={ext})", plain.len());
        }
        Err(e) => {
            eprintln!("decrypt failed: {e}");
            exit(1);
        }
    }
}
