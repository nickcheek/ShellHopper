use std::{env, path::PathBuf, process::Command};

fn main() {
    println!("cargo:rerun-if-changed=src/sftp");
    if env::var("CARGO_CFG_TARGET_OS").unwrap() != "macos" {
        return;
    }
    let arch = match env::var("CARGO_CFG_TARGET_ARCH").unwrap().as_str() {
        "aarch64" => "arm64",
        "x86_64" => "x86_64",
        _ => panic!("unsupported macOS architecture"),
    };
    let out = PathBuf::from(env::var_os("OUT_DIR").unwrap());
    let helper = out.ancestors().nth(3).unwrap().join("ShellHopperSFTP");
    let status = Command::new("xcrun")
        .args([
            "swiftc",
            "-target",
            &format!("{arch}-apple-macosx13.0"),
            "-O",
        ])
        .args([
            "src/sftp/main.swift",
            "src/sftp/Session.swift",
            "src/sftp/Transfers.swift",
            "src/sftp/Editing.swift",
            "-o",
        ])
        .arg(helper)
        .status()
        .expect("Install the Xcode command line tools to build the SFTP window");
    assert!(status.success(), "SFTP window build failed");
}
