use std::{
    env, fs,
    path::{Path, PathBuf},
    process::Command,
};

const BOX2D_REVISION: &str = "178495ba35695aefe9c321e569d2277f06db3b90";

fn main() {
    let manifest = PathBuf::from(env::var_os("CARGO_MANIFEST_DIR").unwrap());
    let root = manifest.parent().unwrap().parent().unwrap();
    let target = env::var("CARGO_CFG_TARGET_OS").unwrap();
    let box2d = if target == "windows" {
        root.join(".build/windows/box2d").join(BOX2D_REVISION)
    } else {
        root.join(".build/checkouts/box2d")
    };
    build_sand(root, &box2d);
    tauri_build::build();
}

fn build_sand(root: &Path, box2d: &Path) {
    assert!(
        box2d.join(".git").exists(),
        "Missing Box2D checkout at {}. On Windows, run Windows/scripts/Build-TokenBar.ps1 first.",
        box2d.display()
    );
    let head = git_output(box2d, &["rev-parse", "HEAD"]);
    assert_eq!(
        head.trim(),
        BOX2D_REVISION,
        "Unexpected Box2D revision at {}",
        box2d.display()
    );
    let dirty = git_output(
        box2d,
        &[
            "status",
            "--porcelain",
            "--untracked-files=all",
            "--",
            "src",
            "include",
            "LICENSE",
        ],
    );
    assert!(
        dirty.is_empty(),
        "The pinned Box2D source checkout has local changes: {}",
        box2d.display()
    );

    let bridge = root.join("Sources/CWorkBuddySand");
    let source = box2d.join("src");
    let include = box2d.join("include");
    for path in [
        &bridge,
        &source,
        &include,
        &box2d.join(".git/HEAD"),
        &root.join("Package.resolved"),
    ] {
        println!("cargo:rerun-if-changed={}", path.display());
    }

    let layout = PathBuf::from(env::var_os("OUT_DIR").unwrap()).join("workbuddy_sand_layout.cpp");
    fs::write(
        &layout,
        r#"
#include "CWorkBuddySand.h"
#include <cstddef>
static_assert(sizeof(WBSandGrain) == 20 && alignof(WBSandGrain) == 4);
static_assert(offsetof(WBSandGrain, x) == 0 && offsetof(WBSandGrain, y) == 4);
static_assert(offsetof(WBSandGrain, radius) == 8 && offsetof(WBSandGrain, id) == 12);
static_assert(offsetof(WBSandGrain, isLower) == 16 && sizeof(bool) == 1);
static_assert(WBSandCapacity == 5390);
"#,
    )
    .expect("write Box2D bridge layout checks");
    // Link the bridge before the engine it references.
    cc::Build::new()
        .cpp(true)
        .std("c++17")
        .opt_level(2)
        .include(bridge.join("include"))
        .include(&include)
        .file(bridge.join("WorkBuddySand.cpp"))
        .file(layout)
        .compile("workbuddy_sand");

    let c_flags = || {
        let mut build = cc::Build::new();
        build
            .std("c17")
            .opt_level(2)
            .include(&include)
            .include(&source);
        build
    };
    let mut engine = c_flags();
    let compiler = engine.get_compiler();
    let arch = env::var("CARGO_CFG_TARGET_ARCH").unwrap();
    let separate_avx2 = compiler.is_like_msvc()
        && !compiler.is_like_clang_cl()
        && matches!(arch.as_str(), "x86" | "x86_64");
    let mut sources = fs::read_dir(&source)
        .expect("read pinned Box2D sources")
        .map(|entry| entry.expect("read Box2D source entry").path())
        .filter(|path| path.extension().is_some_and(|extension| extension == "c"))
        .collect::<Vec<_>>();
    sources.sort();
    for path in sources {
        if separate_avx2
            && path
                .file_name()
                .is_some_and(|name| name == "contact_solver_w8.c")
        {
            // Match upstream CMake: runtime dispatch keeps AVX2 local to the width-eight solver.
            engine.objects(
                c_flags()
                    .flag("/arch:AVX2")
                    .file(path)
                    .compile_intermediates(),
            );
        } else {
            engine.file(path);
        }
    }
    engine.compile("workbuddy_box2d");
}

fn git_output(checkout: &Path, args: &[&str]) -> String {
    let output = Command::new("git")
        .current_dir(checkout)
        .args(args)
        .output()
        .expect("run git to verify Box2D");
    assert!(
        output.status.success(),
        "Could not verify Box2D: {}",
        String::from_utf8_lossy(&output.stderr)
    );
    String::from_utf8(output.stdout).expect("valid git output")
}
