include!("../scripts/build_info.rs");

fn main() {
    embed_build_info();
    tauri_build::build()
}
