include!("../../scripts/build_info.rs");

fn main() {
    embed_build_info();
    let config = slint_build::CompilerConfiguration::new().with_style("fluent".into());
    // The program's icon and version, as the Explorer shows them.
    if std::env::var("CARGO_CFG_TARGET_OS").as_deref() == Ok("windows") {
        tauri_winres::WindowsResource::new()
            .set_icon("../../src-tauri/icons/icon.ico")
            .set_manifest(include_str!("fxmp.manifest"))
            .set("ProductName", "fxmp")
            .set("FileDescription", "fxmp")
            .compile()
            .expect("the icon and version of the exe");
    }
    slint_build::compile_with_config("ui/main.slint", config).expect("ui/main.slint compiles");
}
