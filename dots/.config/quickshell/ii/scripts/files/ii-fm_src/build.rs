fn main() {
    for lib in ["gio-2.0", "gobject-2.0", "glib-2.0"] {
        println!("cargo:rustc-link-lib={lib}");
    }
}
