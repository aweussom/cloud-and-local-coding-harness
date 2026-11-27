# Reading files

This session has a small context window. One unlimited `read` of a large file returns 50 KB and two of them fill
the window.

- Before reading a file longer than about 300 lines, use `grep` to find the line numbers you need.
- Every `read` call must pass `limit` (at most 300) together with `offset`. Never call `read` on a large file
  without `limit`.
- To cover a whole file, search it with `grep` for the pattern you are after; do not page through it.
