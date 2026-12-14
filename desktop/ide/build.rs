fn main() {
    println!("cargo:rerun-if-changed=y3-ide.rc");
    println!("cargo:rerun-if-changed=assets/y3.ico");
    if std::env::var("CARGO_CFG_TARGET_OS").as_deref() == Ok("windows") {
        let version = format!("Y3_VERSION=\"{}\"", env!("CARGO_PKG_VERSION"));
        embed_resource::compile("y3-ide.rc", [version]).manifest_optional().expect("y3-ide.rc");
    }
}
