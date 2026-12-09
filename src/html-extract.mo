module HtmlExtract
expose PageMetadata(..), decode_entities, collapse_whitespace, extract
use LinkUrl
use Url

max_archived_chars = 100000
max_excerpt_chars = 280

struct PageMetadata
  title: Text
  excerpt: Text
  cover_url: Text
  canonical_url: Option(Text)
  readable_text: Text
end

fn decode_entities(raw: Text) : Text
  examples
    decode_entities("Mo &amp; SQLite &lt;3&gt; &quot;fast&quot; &#39;ok&#39;") ==
      "Mo & SQLite <3> \"fast\" 'ok'"
    decode_entities("plain text") == "plain text"
  end

  raw.replace("&nbsp;", " ").replace("&quot;", "\"").replace("&#34;", "\"").replace("&#39;", "'")
    .replace("&#x27;", "'").replace("&#X27;", "'").replace("&apos;", "'").replace("&lt;", "<")
    .replace("&gt;", ">").replace("&mdash;", "—").replace("&ndash;", "–").replace("&hellip;", "...")
    .replace("&rsquo;", "'").replace("&lsquo;", "'").replace("&rdquo;", "\"").replace(
      "&ldquo;",
      "\""
    ).replace("&amp;", "&")
end

fn collapse_whitespace(raw: Text) : Text
  examples
    collapse_whitespace("  hello \n\t  world  ") == "hello world"
    collapse_whitespace("") == ""
  end

  promise "collapse_whitespace is idempotent and trimmed"
    collapse_whitespace(result) == result and result.trim == result
  end

  raw.words.join(" ")
end

fn strip_tag_blocks(html: Text, tag_name: Text) : Text
  lower_tag = tag_name.ascii_lowercase
  open_marker = "<#{lower_tag}"
  close_marker = "</#{lower_tag}>"
  var out = []
  var rest = html
  while true
    lower_rest = rest.ascii_lowercase
    start_idx = case lower_rest.find(open_marker)
      Some(idx): idx
      None:
        out = out.append(rest)
        break
    end
    before = rest.bytes.slice(0, start_idx).decode_utf8 or ""
    out = out.append(before)
    after_open = rest.bytes.slice(start_idx, rest.byte_count).decode_utf8 or ""
    lower_after = after_open.ascii_lowercase
    case lower_after.find(close_marker)
      Some(end_idx):
        skip_to = end_idx + close_marker.byte_count
        rest = after_open.bytes.slice(skip_to, after_open.byte_count).decode_utf8 or ""
      None: break
    end
  end
  out.join(" ")
end

fn strip_html_comments(html: Text) : Text
  var out = []
  var rest = html
  while true
    start_idx = case rest.find("<!--")
      Some(idx): idx
      None:
        out = out.append(rest)
        break
    end
    before = rest.bytes.slice(0, start_idx).decode_utf8 or ""
    out = out.append(before)
    after = rest.bytes.slice(start_idx + 4, rest.byte_count).decode_utf8 or ""
    case after.find("-->")
      Some(end_idx): rest = after.bytes.slice(end_idx + 3, after.byte_count).decode_utf8 or ""
      None: break
    end
  end
  out.join(" ")
end

fn inline_tag_name?(raw: Text) : Bool
  name = raw.ascii_lowercase
  name == "a" or
    name == "abbr" or
    name == "b" or
    name == "cite" or
    name == "code" or
    name == "em" or
    name == "i" or
    name == "kbd" or
    name == "mark" or
    name == "q" or
    name == "s" or
    name == "small" or
    name == "span" or
    name == "strong" or
    name == "sub" or
    name == "sup" or
    name == "time" or
    name == "u"
end

fn strip_all_tags(html: Text) : Text
  var out = []
  var in_tag = false
  var quote_ch = ' '
  var tag_chars = []
  for ch in html.chars
    if in_tag
      if quote_ch != ' '
        if ch == quote_ch
          quote_ch = ' '
        end
      else if ch == '"' or ch == '\''
        quote_ch = ch
      else if ch == '>'
        in_tag = false
        raw_tag = Text.from_chars(tag_chars).trim
        tag_name = (raw_tag.drop_prefix("/") or raw_tag).words.first or ""
        clean_name = tag_name.drop_suffix("/") or tag_name
        if not inline_tag_name?(clean_name)
          out = out.append(' ')
        end
        tag_chars = []
      else
        if tag_chars.size < 24
          tag_chars = tag_chars.append(ch)
        end
      end
    else if ch == '<'
      in_tag = true
      tag_chars = []
    else if ch != '\u{0}'
      out = out.append(ch)
    end
  end
  Text.from_chars(out)
end

fn extract_tag_inner(html: Text, tag_name: Text) : Option(Text)
  lower_html = html.ascii_lowercase
  open_pat = "<#{tag_name.ascii_lowercase}"
  close_pat = "</#{tag_name.ascii_lowercase}>"
  open_idx = try lower_html.find(open_pat)
  after_open = html.bytes.slice(open_idx, html.byte_count).decode_utf8 or ""
  gt_idx = try after_open.find(">")
  inner_start = after_open.bytes.slice(gt_idx + 1, after_open.byte_count).decode_utf8 or ""
  close_idx = try inner_start.ascii_lowercase.find(close_pat)
  raw_inner = inner_start.bytes.slice(0, close_idx).decode_utf8 or ""
  cleaned = collapse_whitespace(decode_entities(strip_all_tags(raw_inner)))
  return None if cleaned.empty?
  Some(cleaned)
end

fn parse_tag_attributes(tag_body: Text) : Map(Text, Text)
  chars = tag_body.chars
  n = chars.size
  var i = 0
  while i < n and not (chars.get(i) or ' ').ascii_white_space?
    i += 1
  end

  var attrs = {}
  while i < n
    while i < n and ((chars.get(i) or ' ').ascii_white_space? or (chars.get(i) or ' ') == '/')
      i += 1
    end
    break if i >= n
    var name_chars = []
    while i < n
      ch = chars.get(i) or ' '
      break if ch == '=' or ch.ascii_white_space? or ch == '/' or ch == '>'
      name_chars = name_chars.append(ch)
      i += 1
    end
    attr_name = Text.from_chars(name_chars).ascii_lowercase
    while i < n and (chars.get(i) or ' ').ascii_white_space?
      i += 1
    end
    if i < n and (chars.get(i) or ' ') == '='
      i += 1
      while i < n and (chars.get(i) or ' ').ascii_white_space?
        i += 1
      end
      var val_chars = []
      if i < n and ((chars.get(i) or ' ') == '"' or (chars.get(i) or ' ') == '\'')
        q = chars.get(i) or '"'
        i += 1
        while i < n and (chars.get(i) or ' ') != q
          val_chars = val_chars.append(chars.get(i) or ' ')
          i += 1
        end
        if i < n
          i += 1
        end
      else
        while i < n and
          not (chars.get(i) or ' ').ascii_white_space? and
          (chars.get(i) or ' ') != '>'
          val_chars = val_chars.append(chars.get(i) or ' ')
          i += 1
        end
      end
      if not attr_name.empty?
        attrs = attrs.set(attr_name, decode_entities(Text.from_chars(val_chars)).trim)
      end
    end
  end
  attrs
end

fn collect_tags(html: Text, tag_name: Text) : List(Map(Text, Text))
  marker = "<#{tag_name.ascii_lowercase}"
  var results = []
  var rest = html
  var guard = 0
  while guard < 512
    guard += 1
    lower = rest.ascii_lowercase
    idx = case lower.find(marker)
      Some(pos): pos
      None: break
    end
    tail = rest.bytes.slice(idx + 1, rest.byte_count).decode_utf8 or ""
    gt_idx = case tail.find(">")
      Some(pos): pos
      None: break
    end
    tag_body = tail.bytes.slice(0, gt_idx).decode_utf8 or ""
    next_char_ok? = case tag_body.bytes.get(tag_name.byte_count)
      None: true
      Some(b): b == b' ' or b == b'\t' or b == b'\n' or b == b'\r' or b == b'/'
    end
    if next_char_ok?
      results = results.append(parse_tag_attributes(tag_body))
    end
    rest = tail.bytes.slice(gt_idx + 1, tail.byte_count).decode_utf8 or ""
  end
  results
end

fn find_meta_content(metas: List(Map(Text, Text)), key_name: Text) : Option(Text)
  target = key_name.ascii_lowercase
  for attrs in metas
    prop = (attrs.get("property") or "").ascii_lowercase
    name = (attrs.get("name") or "").ascii_lowercase
    if prop == target or name == target
      val = collapse_whitespace(attrs.get("content") or "")
      return Some(val) if not val.empty?
    end
  end
  None
end

fn find_canonical_href(links: List(Map(Text, Text))) : Option(Text)
  for attrs in links
    rel = (attrs.get("rel") or "").ascii_lowercase
    if rel.words.any?(fn(w) w == "canonical" end)
      href = (attrs.get("href") or "").trim
      return Some(href) if not href.empty?
    end
  end
  None
end

fn resolve_public_url(raw_href: Text, base_url: Text) : Option(Text)
  trimmed = raw_href.trim
  return None if trimmed.empty?
  resolved = case Url.parse(base_url)
    Some(base):
      case Url.resolve(base, trimmed)
        Some(u): u.to_text
        None: trimmed
      end
    None: trimmed
  end
  case LinkUrl.check_fetch_url(resolved)
    Ok(checked): Some(checked.canonical_url)
    Error(_): None
  end
end

fn truncate_chars(text: Text, max_chars: Int) : Text
  chars = text.chars
  return text if chars.size <= max_chars
  Text.from_chars(chars.take(max_chars)).trim
end

fn extract_readable_text(html: Text) : Text
  cleaned = strip_tag_blocks(
    strip_tag_blocks(
      strip_tag_blocks(
        strip_tag_blocks(
          strip_tag_blocks(strip_tag_blocks(strip_html_comments(html), "script"), "style"),
          "noscript"
        ),
        "svg"
      ),
      "template"
    ),
    "head"
  )
  plain = collapse_whitespace(decode_entities(strip_all_tags(cleaned)))
  truncate_chars(plain, max_archived_chars)
end

fn extract(html: Text, base_url: Text) : PageMetadata
  promise "extracted readable text has no NUL bytes and stays within max_archived_chars"
    not result.readable_text.contains?("\u{0}") and
      result.readable_text.char_count <= max_archived_chars
  end

  metas = collect_tags(html, "meta")
  links = collect_tags(html, "link")

  title = find_meta_content(metas, "og:title") or (
    find_meta_content(metas, "twitter:title") or (extract_tag_inner(html, "title") or "")
  )

  readable = extract_readable_text(html)

  meta_desc = find_meta_content(metas, "og:description") or (
    find_meta_content(metas, "description") or (
      find_meta_content(metas, "twitter:description") or ""
    )
  )
  excerpt = if not meta_desc.empty?
    truncate_chars(meta_desc, max_excerpt_chars)
  else
    truncate_chars(readable, max_excerpt_chars)
  end

  raw_cover = find_meta_content(metas, "og:image") or (
    find_meta_content(metas, "twitter:image") or ""
  )
  cover_url = resolve_public_url(raw_cover, base_url) or ""

  canonical_url = case find_canonical_href(links)
    Some(href): resolve_public_url(href, base_url)
    None: None
  end

  PageMetadata(
    title: title,
    excerpt: excerpt,
    cover_url: cover_url,
    canonical_url: canonical_url,
    readable_text: readable
  )
end

test "extracts OpenGraph metadata, canonical URL, safe cover URL, and strips scripts/styles from messy HTML"
  html = """
    <!doctype html>
    <html>
    <HEAD>
      <TITLE>Fallback &amp; Title</TITLE>
      <meta property="og:title" content="Mo &amp; Living Software" />
      <meta name="description" content="Pure-Mo web server &amp; SQLite FTS5 notes.">
      <meta property="og:image" content="/images/cover.png">
      <link rel="canonical" href="/articles/mo-living/?utm_source=x">
      <style>body { color: red; }</style>
    </HEAD>
    <body>
      <!-- secret comment -->
      <script>alert("xss");</script>
      <article>
        <h1>Mo &amp; Living Software</h1>
        <p>Zero-downtime live upgrades with <strong>durable actors</strong>.</p>
      </article>
      <noscript>Enable JS</noscript>
    </body>
    </html>
    """
  meta = extract(html, "https://docs.example.com/articles/mo-living")
  assert meta.title == "Mo & Living Software"
  assert meta.excerpt == "Pure-Mo web server & SQLite FTS5 notes."
  assert meta.cover_url == "https://docs.example.com/images/cover.png"
  assert meta.canonical_url == Some("https://docs.example.com/articles/mo-living")
  assert meta.readable_text.contains?("Zero-downtime live upgrades with durable actors.")
  assert not meta.readable_text.contains?("alert")
  assert not meta.readable_text.contains?("color: red")
  assert not meta.readable_text.contains?("secret comment")
  assert not meta.readable_text.contains?("Enable JS")
end

test "handles malformed unclosed HTML and rejects unsafe private or javascript cover URLs"
  malformed = """
    <html><head><title>Broken Page
    <meta property="og:image" content="http://169.254.169.254/latest/meta-data/">
    <link rel="canonical" href="javascript://evil">
    </head><body><p>Readable body text even without closing tags<script>evil()
    """
  meta = extract(malformed, "https://example.com/broken")
  assert meta.cover_url == ""
  assert meta.canonical_url == None
  assert meta.readable_text.contains?("Readable body text even without closing tags")
  assert not meta.readable_text.contains?("evil()")
  assert meta.excerpt.contains?("Readable body text")
end
