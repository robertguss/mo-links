module Ui
expose ViewDescriptor(..),
render_login_page,
render_library_page,
render_reader_page,
render_save_page,
render_settings_page,
bookmarklet_href
use Inertia
use Store

struct ViewDescriptor
  key: Text
  label: Text
  active_collection_id: Option(Int)
end

fn base_css() : Text
  """
  :root {
    --bg: #f7f8f6;
    --surface: #ffffff;
    --ink: #141917;
    --muted: #525e58;
    --line: #e2e6e1;
    --accent: #184e3b;
    --accent-hover: #123b2d;
    --danger: #9b2c2c;
    --text-heading: 1.125rem;
    --text-body: 0.9375rem;
    --text-meta: 0.8125rem;
  }
  * { box-sizing: border-box; }
  html, body { margin: 0; padding: 0; background: var(--bg); color: var(--ink); font-family: -apple-system, BlinkMacSystemFont, "Segoe UI", Roboto, Helvetica, Arial, sans-serif; font-size: 16px; line-height: 1.5; -webkit-font-smoothing: antialiased; }
  a { color: var(--accent); text-decoration: none; }
  a:hover { text-decoration: underline; }
  .topbar { position: sticky; top: 0; z-index: 20; background: var(--surface); border-bottom: 1px solid var(--line); }
  .topbar-inner { max-width: 1120px; margin: 0 auto; padding: 0.75rem 1.25rem; display: flex; align-items: center; gap: 1rem; }
  .brand { font-family: Georgia, "Iowan Old Style", "Times New Roman", serif; font-size: 1.375rem; font-weight: 700; letter-spacing: -0.02em; color: var(--ink); white-space: nowrap; }
  .brand:hover { text-decoration: none; }
  .search-form { flex: 1; display: flex; max-width: 460px; }
  .search-input { width: 100%; padding: 0.5rem 0.75rem; border: 1px solid var(--line); border-radius: 6px; font-size: var(--text-body); background: var(--bg); color: var(--ink); }
  .search-input:focus { outline: 2px solid var(--accent); outline-offset: 1px; background: var(--surface); }
  .top-links { display: flex; align-items: center; gap: 0.875rem; margin-left: auto; font-size: var(--text-body); }
  .link-btn { background: none; border: 0; padding: 0; font: inherit; color: var(--muted); cursor: pointer; }
  .link-btn:hover { color: var(--ink); text-decoration: underline; }
  .workspace { max-width: 1120px; margin: 0 auto; padding: 1.25rem; display: grid; grid-template-columns: 224px minmax(0, 1fr); gap: 2rem; align-items: start; }
  .sidebar { position: sticky; top: 4.5rem; }
  .nav-group { list-style: none; margin: 0; padding: 0; display: flex; flex-direction: column; gap: 0.125rem; }
  .nav-divider { border: 0; border-top: 1px solid var(--line); margin: 0.875rem 0; }
  .nav-item a { display: flex; justify-content: space-between; align-items: center; padding: 0.45rem 0.65rem; border-radius: 6px; color: var(--ink); font-size: var(--text-body); transition: background-color 160ms cubic-bezier(0.22, 1, 0.36, 1); }
  .nav-item a:hover { background: #ecefe9; text-decoration: none; }
  .nav-item a.active { background: var(--accent); color: #ffffff; font-weight: 600; }
  .nav-item a.active .count { color: rgba(255, 255, 255, 0.85); }
  .count { font-size: var(--text-meta); color: var(--muted); font-variant-numeric: tabular-nums; margin-left: 0.5rem; }
  .main-col { min-width: 0; }
  .page-head { display: flex; flex-wrap: wrap; align-items: baseline; justify-content: space-between; gap: 0.75rem; margin-bottom: 1rem; }
  .page-head h1 { margin: 0; font-family: Georgia, "Iowan Old Style", serif; font-size: 1.625rem; font-weight: 700; letter-spacing: -0.02em; }
  .page-meta { margin: 0; font-size: var(--text-meta); color: var(--muted); font-variant-numeric: tabular-nums; }
  .quick-save { display: flex; gap: 0.5rem; margin-bottom: 1.25rem; padding-bottom: 1.25rem; border-bottom: 1px solid var(--line); }
  .quick-save input[type="url"] { flex: 1; min-width: 0; padding: 0.6rem 0.75rem; border: 1px solid var(--line); border-radius: 6px; background: var(--surface); color: var(--ink); font-size: var(--text-body); }
  .btn-primary { padding: 0.6rem 1rem; border: 0; border-radius: 6px; background: var(--accent); color: #ffffff; font-size: var(--text-body); font-weight: 600; cursor: pointer; white-space: nowrap; transition: background-color 160ms cubic-bezier(0.22, 1, 0.36, 1); }
  .btn-primary:hover { background: var(--accent-hover); }
  .link-list { list-style: none; margin: 0; padding: 0; background: var(--surface); border: 1px solid var(--line); border-radius: 8px; }
  .link-row { display: grid; grid-template-columns: minmax(0, 1fr) auto; gap: 1rem; padding: 1rem 1.15rem; border-bottom: 1px solid var(--line); align-items: start; }
  .link-row:last-child { border-bottom: 0; }
  .link-title { margin: 0 0 0.25rem 0; font-size: var(--text-heading); font-weight: 600; line-height: 1.35; }
  .link-title a { color: var(--ink); }
  .link-title a:hover { color: var(--accent); }
  .link-excerpt { margin: 0 0 0.45rem 0; font-size: var(--text-body); color: var(--muted); max-width: 65ch; }
  .link-meta { margin: 0 0 0.6rem 0; font-size: var(--text-meta); color: var(--muted); font-variant-numeric: tabular-nums; display: flex; flex-wrap: wrap; gap: 0.5rem; }
  .status-broken { color: var(--danger); font-weight: 600; }
  .link-actions { display: flex; flex-wrap: wrap; align-items: center; gap: 0.65rem; font-size: var(--text-meta); }
  .inline-form { display: inline-flex; align-items: center; gap: 0.35rem; margin: 0; }
  .col-select { padding: 0.3rem 0.5rem; border: 1px solid var(--line); border-radius: 5px; background: var(--bg); color: var(--ink); font-size: var(--text-meta); max-width: 170px; }
  .action-btn { background: none; border: 1px solid var(--line); border-radius: 5px; padding: 0.3rem 0.55rem; font-size: var(--text-meta); color: var(--ink); cursor: pointer; }
  .action-btn:hover { background: var(--bg); }
  .action-danger { color: var(--danger); }
  .thumb { width: 88px; height: 64px; object-fit: cover; border-radius: 6px; border: 1px solid var(--line); background: var(--bg); }
  .empty-state { padding: 2.5rem 1.5rem; text-align: center; color: var(--muted); font-size: var(--text-body); background: var(--surface); border: 1px solid var(--line); border-radius: 8px; }
  .sheet { max-width: 720px; margin: 1.75rem auto; padding: 1.75rem 1.5rem; background: var(--surface); border: 1px solid var(--line); border-radius: 8px; }
  .sheet h1 { margin: 0 0 0.75rem 0; font-family: Georgia, "Iowan Old Style", serif; font-size: 1.75rem; line-height: 1.25; letter-spacing: -0.02em; }
  .sheet h2 { margin: 1.5rem 0 0.5rem 0; font-size: var(--text-heading); }
  .reader-body { max-width: 65ch; font-size: var(--text-body); line-height: 1.7; color: var(--ink); white-space: pre-wrap; margin-top: 1.25rem; padding-top: 1.25rem; border-top: 1px solid var(--line); }
  .field { margin-bottom: 1rem; }
  .field label { display: block; font-size: var(--text-body); font-weight: 600; margin-bottom: 0.3rem; }
  .field input { width: 100%; padding: 0.6rem 0.75rem; border: 1px solid var(--line); border-radius: 6px; font-size: var(--text-body); background: var(--surface); color: var(--ink); }
  .alert { padding: 0.65rem 0.85rem; border-radius: 6px; background: #fef2f2; color: var(--danger); border: 1px solid #fecaca; font-size: var(--text-body); margin-bottom: 1rem; }
  .notice { padding: 0.65rem 0.85rem; border-radius: 6px; background: #ecfdf5; color: var(--accent); border: 1px solid #bbf7d0; font-size: var(--text-body); margin-bottom: 1rem; }
  .auth-wrap { max-width: 380px; margin: 4rem auto; padding: 0 1.25rem; }
  .code-block { display: block; padding: 0.55rem 0.75rem; background: var(--bg); border: 1px solid var(--line); border-radius: 6px; font-size: var(--text-meta); overflow-x: auto; }
  @media (max-width: 768px) {
    .topbar-inner { flex-wrap: wrap; padding: 0.65rem 1rem; gap: 0.6rem; }
    .search-form { order: 3; flex: 1 0 100%; max-width: none; }
    .workspace { grid-template-columns: 1fr; padding: 1rem; gap: 1rem; }
    .sidebar { position: static; overflow-x: auto; -webkit-overflow-scrolling: touch; padding-bottom: 0.25rem; }
    .nav-group { flex-direction: row; gap: 0.35rem; width: max-content; }
    .nav-divider { display: none; }
    .nav-item a { white-space: nowrap; border: 1px solid var(--line); background: var(--surface); }
    .nav-item a.active { border-color: var(--accent); }
    .quick-save { flex-direction: column; }
    .link-row { grid-template-columns: 1fr; padding: 0.9rem; }
    .thumb { width: 100%; height: 150px; }
    .sheet { margin: 1rem; padding: 1.25rem; }
  }
  @media (prefers-reduced-motion: reduce) {
    * { transition: none !important; }
  }
  """
end

fn shell_page(title: Text, body_html: Text, extra_script: Text) : Text
  script_tag = if extra_script.empty?: "" else: "<script>#{extra_script}</script>"
  "<!doctype html><html lang=\"en\"><head><meta charset=\"utf-8\"><meta name=\"viewport\" content=\"width=device-width,initial-scale=1\"><title>#{Inertia
    .escape_html(title)}</title><style>#{base_css()}</style></head><body>#{body_html}#{script_tag}</body></html>"
end

fn topbar_html(query: Text, csrf_token: Text) : Text
  "<header class=\"topbar\"><div class=\"topbar-inner\"><a class=\"brand\" href=\"/\">mo-links</a><form class=\"search-form\" method=\"get\" action=\"/\"><input class=\"search-input\" type=\"search\" name=\"q\" value=\"#{Inertia
    .escape_html(query)}\" placeholder=\"Search titles, domains, and archived articles\" aria-label=\"Search library\"></form><nav class=\"top-links\"><a href=\"/settings\">Settings</a><form class=\"inline-form\" method=\"post\" action=\"/logout\"><input type=\"hidden\" name=\"_csrf\" value=\"#{Inertia
    .escape_html(csrf_token)}\"><button class=\"link-btn\" type=\"submit\">Sign out</button></form></nav></div></header>"
end

fn short_date(iso: Text) : Text
  return "" if iso.byte_count < 10
  iso.bytes.slice(0, 10).decode_utf8 or ""
end

fn render_collection_options(collections: List(Store.Collection), current_col_id: Option(Int)) : Text
  unsorted_sel = if current_col_id == None: " selected" else: ""
  var parts = ["<option value=\"\"#{unsorted_sel}>Unsorted</option>"]
  for col in collections
    sel = if current_col_id == Some(col.id): " selected" else: ""
    parts = parts.append(
      "<option value=\"#{col.id}\"#{sel}>#{Inertia.escape_html(col.name)}</option>"
    )
  end
  parts.join("")
end

fn render_bookmark_row(
  link: Store.Bookmark,
  collections: List(Store.Collection),
  csrf_token: Text,
  return_to: Text
) : Text
  escaped_csrf = Inertia.escape_html(csrf_token)
  escaped_return = Inertia.escape_html(return_to)
  excerpt_html = if link.excerpt.trim.empty?
    ""
  else
    "<p class=\"link-excerpt\">#{Inertia.escape_html(link.excerpt)}</p>"
  end
  status_html = if link.status == "broken"
    "<span class=\"status-broken\">Broken</span>"
  else if not link.archived_text.trim.empty?
    "<span>Archived</span>"
  else
    "<span>Pending archive</span>"
  end
  thumb_html = if link.cover_url.trim.empty?
    ""
  else
    "<img class=\"thumb\" src=\"#{Inertia.escape_html(link.cover_url)}\" alt=\"\" loading=\"lazy\" referrerpolicy=\"no-referrer\">"
  end
  trash_or_restore = case link.trashed_at
    Some(_): "<form class=\"inline-form\" method=\"post\" action=\"/links/#{link.id}/restore\"><input type=\"hidden\" name=\"_csrf\" value=\"#{escaped_csrf}\"><input type=\"hidden\" name=\"next\" value=\"#{escaped_return}\"><button class=\"action-btn\" type=\"submit\">Restore</button></form>"
    None: "<form class=\"inline-form\" method=\"post\" action=\"/links/#{link.id}/trash\"><input type=\"hidden\" name=\"_csrf\" value=\"#{escaped_csrf}\"><input type=\"hidden\" name=\"next\" value=\"#{escaped_return}\"><button class=\"action-btn action-danger\" type=\"submit\">Trash</button></form>"
  end
  opts_html = render_collection_options(collections, link.collection_id)
  "<li class=\"link-row\" data-link-id=\"#{link.id}\"><div><h2 class=\"link-title\"><a href=\"#{Inertia
    .escape_html(link.url)}\" target=\"_blank\" rel=\"noopener noreferrer\">#{Inertia.escape_html(
      link.title
    )}</a></h2>#{excerpt_html}<div class=\"link-meta\"><span>#{Inertia.escape_html(link.domain)}</span><span>#{Inertia
    .escape_html(short_date(link.created_at))}</span>#{status_html}</div><div class=\"link-actions\"><a class=\"action-btn\" href=\"/links/#{link
    .id}\">Read archive</a><form class=\"inline-form\" method=\"post\" action=\"/links/#{link.id}/move\"><input type=\"hidden\" name=\"_csrf\" value=\"#{escaped_csrf}\"><input type=\"hidden\" name=\"next\" value=\"#{escaped_return}\"><select class=\"col-select\" name=\"collection_id\" aria-label=\"Move to collection\">#{opts_html}</select><button class=\"action-btn\" type=\"submit\">Move</button></form>#{trash_or_restore}</div></div>#{thumb_html}</li>"
end

fn render_sidebar(
  counts: Store.LibraryCounts,
  collections: List(Store.Collection),
  active: ViewDescriptor
) : Text
  all_cls = if active.key == "all": "active" else: ""
  unsorted_cls = if active.key == "unsorted": "active" else: ""
  broken_cls = if active.key == "broken": "active" else: ""
  trash_cls = if active.key == "trash": "active" else: ""
  var col_items = []
  for col in collections
    cls = if active.active_collection_id == Some(col.id): "active" else: ""
    col_items = col_items.append(
      "<li class=\"nav-item\"><a class=\"#{cls}\" href=\"/?collection=#{col.id}\"><span>#{Inertia
        .escape_html(col.name)}</span></a></li>"
    )
  end
  "<aside class=\"sidebar\" aria-label=\"Library views\"><ul class=\"nav-group\"><li class=\"nav-item\"><a class=\"#{all_cls}\" href=\"/?view=all\"><span>All</span><span class=\"count\">#{counts
    .all_count}</span></a></li><li class=\"nav-item\"><a class=\"#{unsorted_cls}\" href=\"/?view=unsorted\"><span>Unsorted</span><span class=\"count\">#{counts
    .unsorted_count}</span></a></li><li class=\"nav-item\"><a class=\"#{broken_cls}\" href=\"/?view=broken\"><span>Broken</span><span class=\"count\">#{counts
    .broken_count}</span></a></li><li class=\"nav-item\"><a class=\"#{trash_cls}\" href=\"/?view=trash\"><span>Trash</span><span class=\"count\">#{counts
    .trash_count}</span></a></li></ul><hr class=\"nav-divider\"><ul class=\"nav-group\">#{col_items
    .join("")}</ul></aside>"
end

fn sse_hydration_script() : Text
  "(function(){if(!window.EventSource)return;var s=new EventSource('/events');var t=null;function refresh(){if(t)return;t=setTimeout(function(){window.location.reload();},400);}s.addEventListener('link_saved',refresh);s.addEventListener('link_updated',refresh);s.addEventListener('link_deleted',refresh);})();"
end

fn render_library_page(
  active: ViewDescriptor,
  counts: Store.LibraryCounts,
  collections: List(Store.Collection),
  links: List(Store.Bookmark),
  query: Text,
  csrf_token: Text,
  return_to: Text
) : Text
  heading = if not query.trim.empty?
    "Search: #{query.trim}"
  else
    active.label
  end
  rows_html = if links.empty?
    "<div class=\"empty-state\">No links in this view yet. Paste a URL above or save from iPhone or browser.</div>"
  else
    items = links.map(fn(l) render_bookmark_row(l, collections, csrf_token, return_to) end)
    "<ul class=\"link-list\">#{items.join("")}</ul>"
  end
  body = "#{topbar_html(query, csrf_token)}<div class=\"workspace\">#{render_sidebar(
    counts,
    collections,
    active
  )}<main class=\"main-col\"><div class=\"page-head\"><h1>#{Inertia.escape_html(heading)}</h1><p class=\"page-meta\">#{links
    .size} shown | #{collections.size} collections | #{counts.unsorted_count} unsorted</p></div><form class=\"quick-save\" method=\"post\" action=\"/save\"><input type=\"hidden\" name=\"_csrf\" value=\"#{Inertia
    .escape_html(csrf_token)}\"><input type=\"url\" name=\"url\" placeholder=\"Paste an https:// link to save to Unsorted\" aria-label=\"Quick save URL\" required><button class=\"btn-primary\" type=\"submit\">Save link</button></form>#{rows_html}</main></div>"
  shell_page("#{heading} | mo-links", body, sse_hydration_script())
end

fn render_reader_page(link: Store.Bookmark, collections: List(Store.Collection), csrf_token: Text) : Text
  escaped_csrf = Inertia.escape_html(csrf_token)
  opts_html = render_collection_options(collections, link.collection_id)
  archive_content = if link.archived_text.trim.empty?
    "<p class=\"page-meta\">No archived article text yet. Background archiving runs automatically for public HTTPS pages.</p>"
  else
    "<div class=\"reader-body\">#{Inertia.escape_html(link.archived_text)}</div>"
  end
  trash_or_restore = case link.trashed_at
    Some(_): "<form class=\"inline-form\" method=\"post\" action=\"/links/#{link.id}/restore\"><input type=\"hidden\" name=\"_csrf\" value=\"#{escaped_csrf}\"><input type=\"hidden\" name=\"next\" value=\"/links/#{link
      .id}\"><button class=\"action-btn\" type=\"submit\">Restore</button></form>"
    None: "<form class=\"inline-form\" method=\"post\" action=\"/links/#{link.id}/trash\"><input type=\"hidden\" name=\"_csrf\" value=\"#{escaped_csrf}\"><input type=\"hidden\" name=\"next\" value=\"/\"><button class=\"action-btn action-danger\" type=\"submit\">Trash</button></form>"
  end
  body = "#{topbar_html("", csrf_token)}<article class=\"sheet\"><p class=\"page-meta\"><a href=\"/\">Back to library</a></p><h1>#{Inertia
    .escape_html(link.title)}</h1><div class=\"link-meta\"><span>#{Inertia.escape_html(link.domain)}</span><span>Saved #{Inertia
    .escape_html(short_date(link.created_at))}</span><a href=\"#{Inertia.escape_html(link.url)}\" target=\"_blank\" rel=\"noopener noreferrer\">Open original</a></div><div class=\"link-actions\"><form class=\"inline-form\" method=\"post\" action=\"/links/#{link
    .id}/move\"><input type=\"hidden\" name=\"_csrf\" value=\"#{escaped_csrf}\"><input type=\"hidden\" name=\"next\" value=\"/links/#{link
    .id}\"><select class=\"col-select\" name=\"collection_id\" aria-label=\"Move to collection\">#{opts_html}</select><button class=\"action-btn\" type=\"submit\">Move</button></form>#{trash_or_restore}</div>#{archive_content}</article>"
  shell_page("#{link.title} | mo-links", body, "")
end

fn render_login_page(error_message: Option(Text)) : Text
  err_block = case error_message
    Some(msg): "<p class=\"alert\" role=\"alert\">#{Inertia.escape_html(msg)}</p>"
    None: ""
  end
  body = "<main class=\"auth-wrap\"><div class=\"sheet\"><h1>mo-links</h1>#{err_block}<form method=\"post\" action=\"/login\"><div class=\"field\"><label for=\"password\">Owner password</label><input id=\"password\" name=\"password\" type=\"password\" autocomplete=\"current-password\" required></div><button class=\"btn-primary\" type=\"submit\">Sign in</button></form></div></main>"
  shell_page("Sign in | mo-links", body, "")
end

fn render_save_page(url: Text, title: Text, csrf_token: Text, notice: Option(Text)) : Text
  banner = case notice
    Some(msg): "<p class=\"notice\" role=\"status\">#{Inertia.escape_html(msg)}</p>"
    None: ""
  end
  body = "#{topbar_html("", csrf_token)}<main class=\"sheet\"><h1>Save to Unsorted</h1>#{banner}<form method=\"post\" action=\"/save\"><input type=\"hidden\" name=\"_csrf\" value=\"#{Inertia
    .escape_html(csrf_token)}\"><div class=\"field\"><label for=\"url\">URL</label><input id=\"url\" name=\"url\" type=\"url\" value=\"#{Inertia
    .escape_html(url)}\" required></div><div class=\"field\"><label for=\"title\">Title (optional)</label><input id=\"title\" name=\"title\" type=\"text\" value=\"#{Inertia
    .escape_html(title)}\"></div><button class=\"btn-primary\" type=\"submit\">Save link</button></form></main>"
  shell_page("Save link | mo-links", body, "")
end

fn bookmarklet_href(origin: Text) : Text
  "javascript:void(window.open('#{origin}/save?url='+encodeURIComponent(location.href)+'&title='+encodeURIComponent(document.title),'mo_links_save','width=480,height=420'))"
end

fn render_settings_page(origin: Text, csrf_token: Text, collections: List(Store.Collection)) : Text
  href = Inertia.escape_html(bookmarklet_href(origin))
  api_endpoint = Inertia.escape_html("#{origin}/api/save")
  escaped_csrf = Inertia.escape_html(csrf_token)
  body = "#{topbar_html("", csrf_token)}<main class=\"sheet\"><h1>Settings and Savers</h1><section><h2>Safari Bookmarklet</h2><p>Drag this button to your bookmarks bar. It opens your signed-in save sheet without embedding any API token.</p><p><a class=\"btn-primary\" href=\"#{href}\">Save to mo-links</a></p></section><section><h2>iPhone Share Sheet Shortcut</h2><ol><li>Create a Shortcut accepting URLs from the Share Sheet.</li><li>Add Get Contents of URL sending POST to <code class=\"code-block\">#{api_endpoint}</code> with header <code>Authorization: Bearer YOUR_TOKEN</code> and JSON body <code>{\"url\": Shortcut Input}</code>.</li><li>Add Show Notification confirming the save.</li></ol></section><section><h2>Chromium Extension</h2><p>Load unpacked folder <code>extension/</code> in Chrome, Arc, or Brave, set server URL <code>#{Inertia
    .escape_html(origin)}</code> and your bearer token in Extension Options, then click the toolbar icon or press Alt+Shift+S.</p></section><section><h2>Collections (#{collections
    .size})</h2><form class=\"quick-save\" method=\"post\" action=\"/collections\"><input type=\"hidden\" name=\"_csrf\" value=\"#{escaped_csrf}\"><input type=\"text\" name=\"name\" placeholder=\"New flat collection name\" aria-label=\"New collection name\" required><button class=\"btn-primary\" type=\"submit\">Create collection</button></form></section><section><h2>Import from Raindrop.io</h2><p>Provide a Raindrop.io test token once to import flat collections and bookmarks idempotently. Tokens are never logged or stored.</p><form method=\"post\" action=\"/import/raindrop\"><input type=\"hidden\" name=\"_csrf\" value=\"#{escaped_csrf}\"><div class=\"field\"><label for=\"raindrop_token\">Raindrop API token</label><input id=\"raindrop_token\" name=\"raindrop_token\" type=\"password\" autocomplete=\"off\" placeholder=\"Leave blank to use RAINDROP_TOKEN env\"></div><button class=\"btn-primary\" type=\"submit\">Run Raindrop import</button></form></section><section><h2>Archive Maintenance</h2><p>Re-queue pending or broken bookmarks for background archiving and FTS5 indexing.</p><form method=\"post\" action=\"/api/rearchive\"><input type=\"hidden\" name=\"_csrf\" value=\"#{escaped_csrf}\"><button class=\"action-btn\" type=\"submit\">Re-archive pending and broken links</button></form></section></main>"
  shell_page("Settings | mo-links", body, "")
end

test "Ui renders escaped library, archive reader, and responsive mobile CSS with zero raw script injection"
  cols = [
    Store.Collection(
      id: 1,
      raindrop_id: None,
      name: "Systems <Mo>",
      sort_order: 0,
      created_at: "2026-12-09T00:00:00Z"
    )
  ]
  links = [
    Store.Bookmark(
      id: 7,
      raindrop_id: None,
      url: "https://example.com/mo",
      canonical_url: "https://example.com/mo",
      domain: "example.com",
      title: "Mo <script>alert(1)</script>",
      excerpt: "Safe excerpt & notes",
      cover_url: "",
      collection_id: None,
      status: "ok",
      http_status: Some(200),
      archived_text: "Archived <b>text</b> body",
      archived_at: Some("2026-12-09T01:00:00Z"),
      trashed_at: None,
      created_at: "2026-12-09T00:00:00Z",
      updated_at: "2026-12-09T01:00:00Z"
    )
  ]
  counts = Store.LibraryCounts(all_count: 1, unsorted_count: 1, broken_count: 0, trash_count: 0)
  html = render_library_page(
    ViewDescriptor(key: "unsorted", label: "Unsorted", active_collection_id: None),
    counts,
    cols,
    links,
    "",
    "csrf_tok",
    "/?view=unsorted"
  )
  assert html.contains?("@media (max-width: 768px)")
  assert html.contains?("Mo &lt;script&gt;alert(1)&lt;/script&gt;")
  assert not html.contains?("<script>alert(1)</script>")
  assert html.contains?("Systems &lt;Mo&gt;")
  assert html.contains?("EventSource('/events')")

  reader = render_reader_page(links.first or stop "l", cols, "csrf_tok")
  assert reader.contains?("Archived &lt;b&gt;text&lt;/b&gt; body")
  assert reader.contains?("Open original")
end
