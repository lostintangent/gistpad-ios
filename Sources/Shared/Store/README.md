# Store

The nouns and where they're kept: gists as GitHub returns them, the phone's
cache of them, drafts, the signed-in account and its preferences, the GitHub
client, photo uploads, and the fixture GitHub that tests run against. It has no
UI, and nothing here decides when to publish or refresh. That's the
[Model](../../Features/Model/README.md). [docs/sync.md](../../../docs/sync.md)
is the promise to the user. The only outside dependency is Supabase's `Auth`,
pinned in `Package.swift`.

Everything follows gistpad.dev's conventions exactly, so the web keeps working
with whatever the phone writes.

## Nouns

| Type | What it is |
|---|---|
| `Gist`, `Gist.File` | A gist and its files as GitHub returns them. |
| `GitHubUser` | A GitHub identity: a gist's owner, and the GitHub side of your account. |
| `GitHubVersion` | A file's text and revision as GitHub had it. A draft's `base` and `conflict` are both one. |
| `GistFileDraft` | One file's unpublished text, with `base`, `sent` and `conflict`. |
| `GistCache` | The phone's copy of your gists and the last text GitHub gave for each file you've opened. |
| `GistPadAccount` | Who's signed in: `github` and `preferences`. |
| `GistPadPreferences`, `Tag` | Tags, pins, accent and autosave, from the account's Supabase metadata. |
| `Failure` | Something you asked for that didn't happen: one true sentence and the one fix that may work. |
| `DailyNote` | One day's file in the `📆 Daily notes` gist, as the Today button reads it. |

## Account

`GistPadAccountStore` signs in with GitHub through Supabase, using PKCE, the
`gist` scope and `gistpad://auth-callback`. The keychain holds the Supabase
session and each account's GitHub token, available after first unlock and never
synced off this device. `connectedAccount()` is the account in Supabase's
session, read at launch without the network, and `refreshAccount()` fetches the
latest metadata. A sign-out on the web ends the session, so the phone asks you to
sign in again. An account whose GitHub identity has no user ID throws
`reconnectGitHub`.

`githubClient(accountID:)` and `imageStorage(accountID:)` are bound to one
account. Without a session they throw `signedOut`, and a missing GitHub token is
`reconnectGitHub`. Signing out keeps that account's drafts on the phone.

## Preferences

Tags, pins and settings live in the account's Supabase metadata, the same place
the web keeps them. `update(_:accountID:)` folds `GistPadPreferences.Change`
values over the latest metadata and writes only the top-level keys that changed,
in one request, so a batch lands whole or not at all. Keys and fields GistPad
doesn't know pass through untouched, and a malformed shape throws instead of
being replaced. Supabase has no compare-and-swap, so a simultaneous web write
can still race.

## GitHub

`GitHubClient` lists a gist, owned or starred, when every file is a note or page
or something they embed, judged by filename alone as the web does: `.md`,
`.html` or `.htm`, `.tldraw`, and an owned `.png`. It reads files, creates
secret gists, and sends targeted file changes: content, rename and delete. Stars
use GitHub's star API, and archiving adds the web's ` [Archived]` suffix to the
description. It also reads and writes gist comments.
Source bytes stay exact. GitHub can't store an empty file, so the web saves an
invisible plus (U+2064) instead, and only this boundary knows it: decoding a
`Gist.File` or a raw download drops it, sending text adds it, and `hasSize(of:)`
compares text with GitHub's size. Its session has no URL cache or cookies and
refuses redirects, and a body that doesn't decode is `.invalidResponse`.
`Failure(error)` is the one place errors are sorted: a 401, a lapsed sign-in or
Supabase refusing the session offers `.reconnect`, a request GitHub or image
storage may take next time offers `.tryAgain`, and GistPad's own errors keep
their sentence with no fix. Anything else, offline included, says GitHub couldn't be reached and
offers `.tryAgain`, never the system's wording. A failure for an alert also has a
`title` that says what didn't happen, like `Couldn’t Pin “Ideas”`.

## Drafts

`GistFileDraftStore` is a SwiftData store on the phone, with no CloudKit. The
app's `default-data-protection` entitlement gives it complete file protection.
It holds at most one `GistFileDraft` per account and file, from your first
keystroke until GitHub has the text. Every write commits before it returns, so
the editor may say a change is saved on this iPhone as soon as `save` does.

`base` and `sent` are as [docs/sync.md](../../../docs/sync.md) defines them, and
`conflict` is GitHub's newer text, once it moved past `base`. `isPublished` means
GitHub has exactly the draft's text with nothing sent or in conflict, and the
store lets such a draft go. So does `isDisposable`: a new gist with no name or writing.

`save(_:text:github:)` stores typing. `keep` stores a note before you type in
it, such as a gist you named. `append(_:to:github:)` adds text from outside the
editor, such as Add to Today, to the end only if the draft hasn't changed since
it was read.

Publishing steps through `recordSent`, `confirm` and `forgetSent`.
`compareWithGitHub` decides everything about GitHub's copy, for both opening a
note and publishing: a copy that matches the draft or its sent text is
confirmed, and any other change from `base` is a conflict, including a file
deleted on GitHub. `resolveConflict` makes GitHub's text the new base with the
text you chose. `join` makes a new day a file of the Daily notes gist, `rename`
follows a rename, and `removeDrafts(accountID:where:)` forgets a gist or file
deleted on GitHub, or a gist that's only on the phone.

## Cache

`GistCache` is one account's owned and starred gists, plus the text and
revision GitHub last gave for each file you've opened, so the library and its
files open instantly and offline. It loads and saves itself in the drafts'
SwiftData container. A cache from an earlier build doesn't decode, and the next
refresh rebuilds it.

## Daily notes

`DailyNote.Day` pins the date and time zone when an action starts.
`DailyNote(cache:drafts:)` reads a day's tasks from the cache and drafts for the
Today button, `DailyNote.draft(for:cache:drafts:)` finds a day you've started on
this iPhone, and `TaskProgress` counts tasks with the web's markers.

`Date.dayRelative(to:locale:calendar:)` dates a change the way Notes lists it,
against a reference day such as the library's today or a widget entry's date:
a time that day, then Yesterday, the weekday that week, and the date before that.

## Links and photos

`Gist.shareURL(filename:)` gives a file's gistpad.dev share link, or nil when the
gist doesn't have that file. A draft that isn't published has no gist, so no link.

`ImageStorage.check(_:)` accepts an image under 50 MB, typed by its own bytes.
`upload(_:gistID:)` posts it to `assets/<gist>/<uuid>.<extension>` the way the web does and
returns its public URL, and `markdown(_:)` gives `![Image](url)`. Assets are
public even when the gist is secret, and there's no upload queue.

## Testing

`FixtureServer`, in debug builds, answers GitHub and Supabase from memory
through a `URLProtocol` session, so tests, previews and fixture launches run the
real clients. `accounts()` returns a `GistPadAccountStore` that signs in to it,
`requests` records every call, and `intercept` injects failures. Tests never
touch the real GitHub or Supabase.
