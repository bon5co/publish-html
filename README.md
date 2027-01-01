# publish-html: publish an HTML page with curl and get a public URL

One HTML file, no account, one request:

```sh
curl -sS -X POST "https://bon5.co/v1/sites?source=github-publish-html-curl" \
  -H "Content-Type: text/html" \
  --data-binary @index.html
```

The answer is JSON with a public `url` and an `edit_key`. The key is shown once, and it is the only way to change or delete the page later. This repository is a small shell script that looks after that part: it checks the upload, prints the link, keeps the key in a private file, and can update and delete. It also takes a folder or an HTML ZIP.

```sh
curl -fsSLO https://raw.githubusercontent.com/bon5co/publish-html/main/publish-html.sh
sh publish-html.sh index.html
```

The pages are hosted on [bon5.co](https://bon5.co/?utm_source=github&utm_medium=article&utm_campaign=bon5-launch), a free static host. **We make bon5.co** (Super Capybara), and the script works with that host only. [Other hosts](#when-another-host-fits-better) fit some jobs better.

## Commands

| Command | What it does |
| --- | --- |
| `sh publish-html.sh index.html` | Publishes one page and prints the public URL |
| `sh publish-html.sh dist` | Zips a folder that has `index.html` at its root and publishes it |
| `sh publish-html.sh site.zip` | Uploads an HTML ZIP and prints the public link |
| `sh publish-html.sh dist --name my-report` | Chooses the address: 5 to 63 lowercase letters, digits and hyphens |
| `sh publish-html.sh check dist` | Lists what would be published and the problems found, and publishes nothing |
| `sh publish-html.sh update dist` | Replaces the whole site and keeps the URL |
| `sh publish-html.sh delete my-report` | Takes the site offline |
| `sh publish-html.sh list` | Lists the sites in the key file |

Only the URL goes to standard output, so this works:

```sh
URL=$(sh publish-html.sh dist)
```

It needs `curl`, `awk`, `od` and, for folders, `zip`. It does not need `jq`.

## What the script takes care of

- **The edit key.** It goes into `.publish-html-keys` in the current folder, with mode 600. In a git repository the script makes git ignore that file before it publishes, and stops if the file is already tracked. The key is never an argument of `curl`, where `ps` would show it.
- **Files you did not mean to upload.** Hidden files such as `.env` and `.git`, and symbolic links, stay out of the ZIP it makes from a folder. A ZIP that you made yourself is sent as it is.
- **A check first.** Each upload goes to the host's `/v1/validate` before it is published. A missing `index.html`, a file type that is refused or a name that is taken stops it there, with the reason and the fix.
- **No second copy.** A path that is already published is not published again. Use `update`.
- **Lost connections.** It tries three times with the same idempotency key, so a retry cannot publish twice.

## When a page looks broken

**Links that start with `/`.** The site lives at `https://bon5.co/<name>/`, so `href="/style.css"` points outside it. Write `href="style.css"`. With Vite, build with `--base=./`. This is the same on any host that puts a site in a subfolder, GitHub Pages project sites included.

**A single page without its CSS or images.** Only the one file was sent. Publish the folder. The script warns about this.

**The old version is still there.** The host's cache keeps a page for up to 60 seconds.

**`rate_limited`.** The host limits how many new sites one IP address can publish. The script prints how long to wait. An update of an existing site does not count as a new one.

## Publish a folder from GitHub Actions

Publish once from your computer, and store the key as a secret of your repository ([gh](https://cli.github.com) does it without showing it):

```sh
sh publish-html.sh site --name your-site-name
awk -F '\t' '$1 == "your-site-name" { printf "%s", $2 }' .publish-html-keys | gh secret set PUBLISH_HTML_KEY
```

Then copy `publish-html.sh` to the root of your repository and [`examples/publish-folder.yml`](examples/publish-folder.yml) to `.github/workflows/`, and put your site name in it. Each push that changes `site/` updates the same URL.

## Limits

Free, from [/v1/limits](https://bon5.co/v1/limits) on 1 January 2027:

- 10 MB a site, 5 MB a file, 100 files.
- html, htm, css, js, mjs, json, png, jpg, jpeg, gif, webp, svg and ico.
- Fonts, PDF, audio and some other types need the paid plan, $5 a month. So do sites of up to 90 MB. Fonts can also be loaded from another host.

## What it cannot do

- **Keep a page private.** Anyone with the link can open it, and search engines may list it. There is no password. Do not publish personal or secret data.
- **Use your own domain,** or run code on a server.
- **Remove the bar.** The free plan adds a small "Published with bon5.co" bar to each HTML page.
- **Keep browser storage apart.** All sites share one domain, so keep nothing private in `localStorage`.
- **Recover a lost key.** Back up `.publish-html-keys`.

By default the host lets others download the files of a listed site and publish a changed copy that names yours. `--no-remix` turns that off when you publish.

Free sites have no expiry, and there is no warranty: keep your own copy. The [terms](https://bon5.co/terms?utm_source=github&utm_medium=article&utm_campaign=bon5-launch) say what may not be published. The same site twice is not allowed, and neither are pages that collect passwords.

## When another host fits better

Read on each host's own pages on 1 January 2027:

| You need | Look at |
| --- | --- |
| Your own domain, or a site of up to 1 GB kept in a repository | [GitHub Pages](https://docs.github.com/en/pages/getting-started-with-github-pages/github-pages-limits) |
| Pages that only some people can open | [GitLab Pages with access control](https://docs.gitlab.com/user/project/pages/) |
| A link for the next hour, from a browser or a command, that you can keep by claiming it | [Cloudflare Drop](https://www.cloudflare.com/drop/) (claim within 60 minutes) or [`netlify deploy --allow-anonymous`](https://docs.netlify.com/deploy/create-deploys/) (within one hour) |
| Thousands of files | [Cloudflare Pages](https://developers.cloudflare.com/pages/platform/limits/) (20,000 on its free plan) |
| Your own server | [pagedrop](https://github.com/rokartur/pagedrop), one Bun program with one token |

## For AI agents

An agent can run this script as it is. The same host also has an MCP server and an agent skill: [bon5co/bon5-skill](https://github.com/bon5co/bon5-skill).

## What the script sends

Your files, the name you choose, and `source=github-publish-html`, which tells us that the publish came from this script. Set `PUBLISH_HTML_SOURCE` to send other words.

## Tests

```sh
sh test.sh          # offline, with a stand-in for curl
sh test.sh --live   # publishes one small site, updates it and deletes it
```

## License

[MIT](LICENSE)
