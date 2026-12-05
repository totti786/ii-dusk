# vendor/

Nothing in here is committed.

`books-rs` is the Books app's backend, an optional extra that ii-dusk does not ship. Build it from
your own books-cli checkout (its `rust/` crate):

```sh
scripts/build-books-rs.sh /path/to/books-cli
```

or point `BOOKS_RS_BIN` at an existing binary. Without it the Books app shows that it is missing.
