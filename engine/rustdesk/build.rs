#[cfg(windows)]
fn build_windows() {
    let file = "src/platform/windows.cc";
    let file2 = "src/platform/windows_delete_test_cert.cc";
    let mut build = cc::Build::new();
    if !cfg!(feature = "flutter") {
        build.cpp(true).std("c++17").define("RUSTDESK_SCITER", None);
        println!("cargo:rerun-if-changed=flutter/windows/runner/service_control.h");
    }
    build.file(file).file(file2).compile("windows");
    println!("cargo:rustc-link-lib=WtsApi32");
    println!("cargo:rerun-if-changed={}", file);
    println!("cargo:rerun-if-changed={}", file2);
}

#[cfg(target_os = "macos")]
fn build_mac() {
    let file = "src/platform/macos.mm";
    let mut b = cc::Build::new();
    if let Ok(os_version::OsVersion::MacOS(v)) = os_version::detect() {
        let v = v.version;
        if v.contains("10.14") {
            b.flag("-DNO_InputMonitoringAuthStatus=1");
        }
    }
    b.flag("-std=c++17").file(file).compile("macos");
    println!("cargo:rerun-if-changed={}", file);
    // remotedisplay: the controller's camera and microphone access, the host's camera sink
    // and the host's virtual mic for camera and microphone forwarding (decisions 0004,
    // 0005, 0021 and 0023).
    for (camera, lib) in [
        ("src/platform/macos_camera_capture.mm", "macos_camera_capture"),
        ("src/platform/macos_mic_capture.mm", "macos_mic_capture"),
        ("src/platform/macos_camera_sink.mm", "macos_camera_sink"),
        ("src/platform/macos_mic_sink.mm", "macos_mic_sink"),
        // remotedisplay: the owner check before a forgotten password is replaced (decision 0042).
        ("src/platform/macos_owner_auth.mm", "macos_owner_auth"),
        // remotedisplay: IPC peers checked by code signature, secrets in the login Keychain
        // (decision 0044).
        ("src/platform/macos_code_identity.mm", "macos_code_identity"),
    ] {
        cc::Build::new().flag("-std=c++17").file(camera).compile(lib);
        println!("cargo:rerun-if-changed={}", camera);
    }
    link_compiler_rt_osx();
    for framework in [
        "AVFoundation",
        "CoreAudio",
        "CoreGraphics",
        "CoreMedia",
        "CoreMediaIO",
        "CoreText",
        "CoreVideo",
        "LocalAuthentication",
        "Security",
        "VideoToolbox",
    ] {
        println!("cargo:rustc-link-lib=framework={}", framework);
    }
}

// remotedisplay: an `@available` check for a macOS newer than MACOSX_DEPLOYMENT_TARGET calls
// compiler-rt's __isPlatformVersionAtLeast. clang's driver links libclang_rt.osx.a for it;
// rustc links with -nodefaultlibs, so ask the C compiler where it is (decision 0039).
#[cfg(target_os = "macos")]
fn link_compiler_rt_osx() {
    let compiler = cc::Build::new().get_compiler();
    let found = std::process::Command::new(compiler.path())
        .arg("-print-file-name=libclang_rt.osx.a")
        .output()
        .ok()
        .and_then(|out| String::from_utf8(out.stdout).ok())
        .map(|path| std::path::PathBuf::from(path.trim()))
        .filter(|path| path.is_absolute() && path.exists());
    match found {
        Some(path) => {
            // An Xcode update moves it (clang/<version>/...): find it again then.
            println!("cargo:rerun-if-changed={}", path.display());
            println!("cargo:rustc-link-arg={}", path.display());
        }
        None => println!(
            "cargo:warning=libclang_rt.osx.a not found: @available checks for a macOS newer than MACOSX_DEPLOYMENT_TARGET won't link"
        ),
    }
}

#[cfg(all(windows, feature = "inline"))]
fn build_manifest() {
    use std::io::Write;
    if std::env::var("PROFILE").unwrap() == "release" {
        let mut res = winres::WindowsResource::new();
        res.set_icon("res/icon.ico")
            .set_language(winapi::um::winnt::MAKELANGID(
                winapi::um::winnt::LANG_ENGLISH,
                winapi::um::winnt::SUBLANG_ENGLISH_US,
            ))
            .set_manifest_file("res/manifest.xml");
        match res.compile() {
            Err(e) => {
                write!(std::io::stderr(), "{}", e).unwrap();
                std::process::exit(1);
            }
            Ok(_) => {}
        }
    }
}

// bionic only exports getifaddrs()/freeifaddrs() from API 24, while the jniLibs
// are built against the API 21 sysroot (flutter/ndk_*.sh). webrtc-util calls
// them, so without this the android link fails on undefined symbols.
fn build_android_ifaddrs() {
    let file = "src/platform/android_ifaddrs.c";
    cc::Build::new().file(file).compile("android_ifaddrs");
    println!("cargo:rerun-if-changed={}", file);
}

fn install_android_deps() {
    let target_os = std::env::var("CARGO_CFG_TARGET_OS").unwrap();
    if target_os != "android" {
        return;
    }
    let mut target_arch = std::env::var("CARGO_CFG_TARGET_ARCH").unwrap();
    if target_arch == "x86_64" {
        target_arch = "x64".to_owned();
    } else if target_arch == "x86" {
        target_arch = "x86".to_owned();
    } else if target_arch == "aarch64" {
        target_arch = "arm64".to_owned();
    } else {
        target_arch = "arm".to_owned();
    }
    let target = format!("{}-android", target_arch);
    let vcpkg_root = std::env::var("VCPKG_ROOT").unwrap();
    let mut path: std::path::PathBuf = vcpkg_root.into();
    if let Ok(vcpkg_root) = std::env::var("VCPKG_INSTALLED_ROOT") {
        path = vcpkg_root.into();
    } else {
        path.push("installed");
    }
    path.push(target);
    println!(
        "cargo:rustc-link-search={}",
        path.join("lib").to_str().unwrap()
    );
    println!("cargo:rustc-link-lib=ndk_compat");
    println!("cargo:rustc-link-lib=c++");
    println!("cargo:rustc-link-lib=OpenSLES");
}

fn main() {
    hbb_common::gen_version();
    install_android_deps();
    #[cfg(all(windows, feature = "inline"))]
    build_manifest();
    #[cfg(windows)]
    build_windows();
    let target_os = std::env::var("CARGO_CFG_TARGET_OS").unwrap();
    if target_os == "macos" {
        #[cfg(target_os = "macos")]
        build_mac();
        println!("cargo:rustc-link-lib=framework=ApplicationServices");
        println!("cargo:rustc-link-lib=framework=ColorSync");
    }
    if target_os == "android" {
        build_android_ifaddrs();
    }
    println!("cargo:rerun-if-changed=build.rs");
}
