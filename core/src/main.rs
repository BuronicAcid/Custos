use anyhow::{Context, Result};
fn main() -> Result<()> {
    let mut args = std::env::args_os().skip(1);
    let root = args.next().context("usage: custos-core LIBRARY JSON")?;
    let query = args.next().context("missing JSON")?;
    println!(
        "{}",
        custos_core::request(
            std::path::Path::new(&root),
            &serde_json::from_str(query.to_str().context("invalid JSON")?)?
        )?
    );
    Ok(())
}
