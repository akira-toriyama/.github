# Read Swift source; write it back with every comment removed — one output
# line per input line, so a reader's NR is still the source line number.
#
#   awk -f swift-strip-comments.awk < File.swift
#
# The ONE comment stripper of the two scanners that read Swift:
# scripts/platform-floor-scan.sh (a Package.swift's floor and dependencies) and
# check 2 of scripts/repo-policy-check.sh (availability gates). Each used to
# carry its own copy of a stripper that tracked `/*` first and knew nothing
# about strings, and both copies went blind the same way (t-003k):
#
#   let p = "/opt/homebrew/Cellar/chord/*/"     a `/*` inside a string
#   // paths like ~/.config/*/settings          a `/*` inside a line comment
#
# each opened a block comment that never closed, and the rest of the file was
# read as a comment. Measured on the fleet's 727 tracked Swift files: 8 opened
# such a false block, 1,647 lines unseen. A floor scan that saw nothing read as
# "no floor declared", which skips the gate check for the whole repo.
#
# So this reads the source the way the compiler does, a character at a time,
# in one of four states:
#
#   code            `//` ends the line; `/*` opens a block; a quote opens a
#                   string
#   block comment   closed by `*/`. Blocks NEST, as Swift's do
#   string          `"…"`, closed by an unescaped quote on the same line
#                   (a single-line string cannot cross a line, so an
#                   unterminated one ends with its line and cannot swallow
#                   what follows); `#"…"#` with any number of `#`, where a
#                   backslash escapes nothing
#   multi-line      `"""` at the end of a line … `"""`, the one state besides
#   string          a block comment that crosses lines
#
# Strings are kept verbatim — the floor (`.macOS("26.0")`) and the dependency
# URLs live in them, and `//` or `/*` inside one is text. A block comment is
# replaced by one space; a line comment by nothing.
#
# NOT MODELLED, on purpose:
#   - string interpolation. In `"a \(f("b")) c"` the inner quotes end and
#     reopen the string, so `b` is read as code. The quote count stays even,
#     so the state after the literal is right; only a comment marker inside an
#     interpolated call's string argument would be misread.
#   - regex literals (`/…/`, `#/…/#`). A quote inside one opens a string that
#     ends with its line.
#
# Plain POSIX awk: this runs under the BSD awk of the macOS runners too.

function hashes_at(p,    cnt) {
  cnt = 0
  while (substr(line, p + cnt, 1) == "#") cnt++
  return cnt
}

BEGIN { depth = 0; mstr = 0; mhash = 0; q = sprintf("%c", 34); q3 = q q q; bs = sprintf("%c", 92) }

{
  line = $0
  # Nothing to decide on a line with no slash and no quote, outside any state.
  if (depth == 0 && !mstr && index(line, "/") == 0 && index(line, q) == 0) { print line; next }

  out = ""; n = length(line); i = 1
  while (i <= n) {
    c = substr(line, i, 1)

    if (depth > 0) {
      two = substr(line, i, 2)
      if (two == "*/") { depth--; i += 2; if (depth == 0) out = out " " }
      else if (two == "/*") { depth++; i += 2 }
      else i++
      continue
    }

    if (mstr) {
      if (c == bs && mhash == 0) { out = out substr(line, i, 2); i += 2; continue }
      if (substr(line, i, 3) == q3 && hashes_at(i + 3) >= mhash) {
        out = out substr(line, i, 3 + mhash); i += 3 + mhash; mstr = 0
        continue
      }
      out = out c; i++
      continue
    }

    two = substr(line, i, 2)
    if (two == "//") break
    if (two == "/*") { depth = 1; i += 2; continue }

    if (c == q || c == "#") {
      # h: the number of `#` in front of the quote (0 for a plain string).
      # j: where the opening quote is.
      h = 0; j = i
      if (c == "#") {
        h = hashes_at(i); j = i + h
        if (substr(line, j, 1) != q) { out = out c; i++; continue }   # `#available`, `#if`
      }
      # A multi-line string opens only where its three quotes end the line:
      # its text must begin on the next one. Anything else on the line makes
      # this a single-line string — `#"""""#` is three quotes of text.
      if (substr(line, j, 3) == q3 && substr(line, j + 3) ~ /^[ \t]*$/) {
        out = out substr(line, i); i = n + 1; mstr = 1; mhash = h
        continue
      }
      k = j + 1
      while (k <= n) {
        ch = substr(line, k, 1)
        if (ch == bs && h == 0) { k += 2; continue }
        if (ch == q && hashes_at(k + 1) >= h) break
        k++
      }
      if (k > n) { out = out substr(line, i); i = n + 1 }
      else { out = out substr(line, i, k + h - i + 1); i = k + h + 1 }
      continue
    }

    out = out c; i++
  }
  print out
}
