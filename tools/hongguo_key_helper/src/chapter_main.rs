mod chapter;

fn main() {
    let args: Vec<String> = std::env::args().skip(1).collect();
    let result = match args.as_slice() {
        [command, book, item] if command == "--chapter" => chapter::load(book, item),
        _ => Err("参数无效：--chapter <book_id> <chapter_id>"),
    };
    match result {
        Ok(payload) => println!("{payload}"),
        Err(message) => {
            eprintln!("{message}");
            std::process::exit(1);
        }
    }
}
