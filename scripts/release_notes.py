#!/usr/bin/env python3
"""Release notes and CHANGELOG.md sections for the commits between two version tags.

Two writers read the same input, the commits in the range:

* `--ai` hands them to a language model (Claude Opus behind an Anthropic Messages API
  gateway; the key comes from RELEASE_NOTES_API_KEY) that writes the same notes in
  English, Simplified Chinese and Korean, merging related commits and leaving internal
  work out. Releases always use it. A reply missing any language is refused.
* Without it the commits are listed in English, grouped by the `type(scope): subject`
  convention the repository follows. That listing is a developer preview: it is not
  published. Documentation, test and tooling commits are counted rather than listed,
  and an unrecognised commit lands under "Other Changes", so none disappears silently.

The layout is conventional-changelog's: `## [x.y.z](<compare link>) (YYYY-MM-DD)`, then
`### English` / `### 简体中文` / `### 한국어` blocks with `####` categories (Features,
Bug Fixes, ...). Every bullet ends with the issues its commits close and links to those
commits, ` (closes [#N](...)) ([abc1234](...))`; the model names the commits, the
script writes the links.

A version's notes are written once, into its CHANGELOG.md section, when the version
is cut. Sections carry all three languages from v1.5.7; older recorded English and
Simplified Chinese sections remain valid. The signed Sparkle feed carries the current
section; the compatibility manifest carries the newest sections for older apps.
`--release-body` publishes only the English part and the compare link
on GitHub, then adds the install footer. Each language block of a new section ends by
thanking the outside contributors whose commits are in the range, by GitHub login;
the script writes that line, not the model. A hand-pushed tag with no section is written
once, into the working tree, before the build. A recorded localized section is reused
without another model request.
A version with a banner picture in Resources/ReleaseBanners/ (`x.y.z.jpg` or `.png`,
and optionally Chinese `x.y.z.zh-Hans` and Korean `x.y.z.ko` pictures) gets an image
line at the top of each language block; languages without a picture share English's.
A version with a developer's note in Resources/ReleaseNotes/ (`x.y.z.md`, `x.y.z.zh-Hans.md`
and `x.y.z.ko.md`, all three or none) gets it under its own heading after the summary,
word for word: the model never sees or rewrites it.
A `##` heading that is not a version — `## Unreleased`, a prerelease token, or a
heading inside the notes — stops publishing. The app rejects that whole changelog,
so the heading is not kept and not dropped.

    python3 scripts/release_notes.py                              # English listing, not for publish
    python3 scripts/release_notes.py --ai --tag v0.6.0 --to HEAD  # trilingual notes, before the tag exists
    python3 scripts/release_notes.py --tag v0.6.0 --release-body --output notes.md
    python3 scripts/release_notes.py --ai --changelog --apply
    python3 scripts/release_notes.py --rebuild-changelog --apply

`CHANGELOG.md` is written with `--apply`, and also when `--release-body` has to
generate the current section. `--output` writes the file it is given.
"""
from __future__ import annotations

import argparse
from datetime import date
import json
import os
from pathlib import Path
import re
import subprocess
import sys
import time
from typing import NamedTuple
import urllib.error
import urllib.request

from lib import dmg
from lib.glyphs import markers
from lib.paths import PROJECT_YML, ROOT

MARK = markers()
CHANGELOG = ROOT / "CHANGELOG.md"
# A version's banner picture, committed before the version is cut; GitHub shows it in
# CHANGELOG.md and on the release page.
BANNERS = Path("Resources") / "ReleaseBanners"
BANNER_TYPES = (".png", ".jpg")
BANNER = re.compile(r"^!\[(?P<alt>[^\]\n]*)\]\((?P<path>Resources/ReleaseBanners/(?P<name>[^/)\s]+))\)[ \t]*$", re.MULTILINE)
# A version's note from the developer, committed before the version is cut in every language,
# with the same file-name suffixes as the banners. It is printed as written, never by the model.
DEVELOPER_NOTES = Path("Resources") / "ReleaseNotes"
APPLICATION = "WallpaperMachine"

# `type(scope)!: subject`, the convention docs/conventions.md describes.
CONVENTIONAL = re.compile(r"^(?P<type>[a-z]+)(?:\((?P<scope>[^)]*)\))?(?P<breaking>!)?:[ \t]*(?P<subject>.+)$")
VERSION_TAG = re.compile(r"^v?(\d+)\.(\d+)\.(\d+)$")
# The Version workflow's own commit; it describes the release, it is not part of it.
BUMP_COMMIT = re.compile(r"^chore: bump version to \d+\.\d+\.\d+$")
BREAKING_BODY = re.compile(r"^BREAKING[ -]CHANGE:", re.MULTILINE)
MARKETING_VERSION = re.compile(r'MARKETING_VERSION:\s*"([^"]+)"')
# GitHub's closing keywords followed by a same-repository issue: `Fixes #12`, `closes: #3`.
CLOSING_REF = re.compile(r"\b(?:close[sd]?|fix(?:e[sd])?|resolve[sd]?):?[ \t]+#(\d+)\b", re.IGNORECASE)
# `## [x.y.z](<compare link>) (YYYY-MM-DD)`; the older `## x.y.z — YYYY-MM-DD` is still read.
LINKED_HEADING = re.compile(r"^\[(?P<token>[^\]\n]*)\]\((?P<url>[^)\s]+)\)(?: \((?P<date>\d{4}-\d{2}-\d{2})\))?[ \t]*$")
# Where version headings link when no repository is known (no GitHub origin remote).
DEFAULT_REPOSITORY = "WallpaperMachine/WallpaperMachine"
REMOTE_SLUG = re.compile(r"(?:https://github\.com/|git@github\.com:)(?P<slug>[^/]+/[^/\s]+?)(?:\.git)?/?$")
DEPLOYMENT_TARGET = re.compile(r"MACOSX_DEPLOYMENT_TARGET:\s*\"?([\d.]+)")

# One bullet, one line: past this a subject is cut at a word boundary and the linked
# commit carries the rest.
SUBJECT_LIMIT = 140
# A commit's link text, conventional-changelog's short hash.
SHORT_HASH = 7

# Boundary between the notes the in-app updater shows and the download instructions
# that belong only to the release page. App/Services/GitHub reads the same marker.
NOTES_END = "<!-- release-notes-end -->"

FIELD = "\x1f"
RECORD = "\x1e"

# Where a commit type is reported. A type that is absent is user-visible by
# default: an unrecognised commit is listed under "Other Changes", never hidden.
GROUPS = {
    "feat": "features",
    "fix": "fixes",
    "perf": "performance",
    "docs": "internal",
    "test": "internal",
    "tests": "internal",
    "chore": "internal",
    "ci": "internal",
    "build": "internal",
    "style": "internal",
    "refactor": "internal",
}
# Listed commit groups -> the category they share with the model's notes.
SECTIONS = (
    ("breaking", "breaking"),
    ("features", "new"),
    ("fixes", "fixed"),
    ("performance", "performance"),
    ("other", "other"),
)

CHANGELOG_PREAMBLE = """\
# Changelog

Every published version, newest first. Each section is written when its version is
cut, by [`scripts/release_notes.py`](scripts/release_notes.py) from the commits
between two version tags: a language model writes them up for users, where older
sections list the commits. A section's heading links the version to its comparison
with the previous one and gives the release date. Under it, the same notes in English,
Simplified Chinese and Korean (from 1.5.7; earlier sections keep their original
translations) are grouped into Features, Bug Fixes and the other categories, and
newer bullets end with the issues they close and the commits they describe. The
update offer shows the new version's localized notes. Settings → About shows installed
release history offline; the GitHub Release body repeats only the English notes.
See [docs/release.md](docs/release.md) for how a version is cut.

"""

# The release-notes model. Every setting but the key has a default; the key is a
# secret and only ever comes from the environment.
API_KEY_VARIABLE = "RELEASE_NOTES_API_KEY"
API_BASE_VARIABLE = "RELEASE_NOTES_API_BASE"
MODEL_VARIABLE = "RELEASE_NOTES_MODEL"
API_BASE = "https://sub2api.moraxcheng.me"
MODEL = "claude-opus-5-5"
# Cloudflare in front of the gateway refuses urllib's default agent (error 1010).
USER_AGENT = "WallpaperMachine-release-notes"
# Room for the notes and for any thinking the gateway turns on. The reply streams, so
# a slow answer never trips a proxy's time-to-first-byte limit; a quiet connection
# times out after READ_TIMEOUT and the whole reply after DEADLINE seconds, because the
# Version workflow holds its branch lock while it waits.
MAX_TOKENS = 32000
READ_TIMEOUT = 120
DEADLINE = 600
# What the model reads of each commit: user-visible commits bring their body, cut at
# BODY_LIMIT, until BODIES_BUDGET characters are spent; the rest bring their subject.
# A squash merge's body is read per commit it lists, each with its own BODY_LIMIT.
BODY_LIMIT = 1500
BODIES_BUDGET = 120_000
# A squash merge lists each of its commits as `* type(scope): subject`, then its body.
SQUASHED = re.compile(r"^\* (?=[a-z]+(?:\([^)]*\))?!?:)", re.MULTILINE)
# Trailers and the rule GitHub puts before a squash merge's own; they only spend the budget.
TRAILER = re.compile(r"^(?:(?:co-authored-by|signed-off-by|reviewed-by|claude-session):.*|-{3,}[ \t]*)$",
                     re.IGNORECASE | re.MULTILINE)
# Who a release thanks: the GitHub accounts behind the commits of the range, from a
# `<id>+login@users.noreply.github.com` address or, with RELEASE_NOTES_GITHUB_TOKEN set,
# GitHub's own record of each commit's author. Maintainers, the coding agents that
# commit for them and bots are not thanked; an address GitHub links to no account is
# not credited, so a maintainer's new address can never be thanked by name.
GITHUB_TOKEN_VARIABLE = "RELEASE_NOTES_GITHUB_TOKEN"
GITHUB_API = "https://api.github.com"
GITHUB_TIMEOUT = 20
MAINTAINERS = frozenset({"bobbyhuang-dev", "fzlzjerry", "t3code"})
NOREPLY = re.compile(r"^(?:\d+\+)?(?P<login>[^@\s]+)@users\.noreply\.github\.com$", re.IGNORECASE)
LOGIN = re.compile(r"^[A-Za-z0-9](?:[A-Za-z0-9-]{0,38})$")
CO_AUTHOR = re.compile(r"^co-authored-by:[ \t]*[^<\n]*<(?P<email>[^>\n]+)>[ \t]*$", re.IGNORECASE | re.MULTILINE)
MODEL_SECTIONS = (
    ("highlights", "Highlights"),
    ("breaking", "Breaking Changes"),
    ("new", "Features"),
    ("improved", "Improvements"),
    ("fixed", "Bug Fixes"),
)
# Shared version boundary with the app's release-history validation.
KOREAN_NOTES_VERSION = (1, 5, 7)
SYSTEM_PROMPT = """\
You are the release editor for WallpaperMachine, a native macOS app for Apple silicon \
that plays Wallpaper Engine scene, video and web wallpapers on the desktop and, \
experimentally, the lock screen. Its control panel manages the wallpaper library, \
browses and downloads Steam Workshop items and holds the settings. The panel ships \
in English, Simplified Chinese (简体中文) and Korean (한국어).

You turn the commits of one release into the notes users read on the GitHub release \
page, in CHANGELOG.md and in the app's update window. Write each note three times: \
once in English, once in Simplified Chinese, once in Korean. All three say the same thing.

Rules:
- Write for people who use the app, not for its developers: what they can do now, \
what works better, what no longer goes wrong. No code identifiers, file or class \
names, commit hashes, test names or internal jargon. Lead with the benefit and name \
the thing the user sees (a wallpaper, a window, a setting), in the active voice: \
"Text layers now show their outline and shadow", not "Implemented text outline \
rendering". Do not open several bullets in a row with the same words.
- Report only what the commits support. Never invent features, numbers, platforms or \
dates. Leave a change out when you cannot tell whether users would notice it.
- Leave out purely internal work: documentation, tests, CI, refactoring, build \
tooling and verification records.
- One bullet per user-visible change, in all three languages. Merge commits that describe \
the same change. When many commits fix or extend one area (for example text layers, \
particles or lighting in scenes), write one bullet for the area that names what users \
will see, not one per commit; keep each section to about 15 bullets, so a long \
release reads in a few minutes. The chinese and korean strings \
of a bullet are the english string's equivalents, not summaries of different changes \
and not copies of the English or of each other.
- Each string is one plain sentence, at most 30 words, with no trailing period and no \
Markdown, links or emoji. chinese is Simplified Chinese, not Traditional, not a \
romanization, and not English with a character added; write it the way a Chinese \
Mac app would, not word for word. korean is natural Korean in Hangul, not Chinese, \
romanization or English with a Hangul character added. Order each list by how much \
it matters to users. Keep product names (WallpaperMachine, Wallpaper \
Engine, Steam, Workshop, pixiv, macOS) as they are.
- Name places in the app the way the panel does (English / Chinese / Korean): \
Settings / 设置 / 설정, General / 通用 / 일반, Appearance / 外观 / 화면 모드, \
Performance / 性能 / 성능, Playback / 播放 / 재생, Library & Steam / 壁纸库与 Steam / 보관함 및 Steam, \
Library / 壁纸库 / 보관함, Steam Workshop / Steam 创意工坊 / Steam 창작마당, \
Collections / 合集 / 컬렉션, Now Playing / 正在播放 / 지금 재생 중, \
Downloads / 下载 / 다운로드, About / 关于 / 정보, Lock screen / 锁定屏幕 / 잠금 화면.
- highlights: only when the user turn says this is a feature release, the three to \
five changes that define it, most important first, each one sentence a user would \
repeat to a friend. A highlight may sum up several bullets of the other sections, \
which still list those changes. Otherwise an empty list.
- breaking: changes that make users act or take away behaviour they relied on. new: \
things users can do that they could not before. improved: faster, smoother or \
clearer behaviour, performance included. fixed: problems that no longer happen, \
described by what the user saw. A section is the same length in all three languages.
- summary: one or two sentences on what the release means for users, its theme \
first, in all three languages, or empty strings in all three when the lists say it all. Never \
fill only some languages. Do not list the changes again.
- Claims: never claim energy, battery or power savings, even when a commit measured \
less work. Never call anything fully supported or fully compatible. Keep \
"optional", "experimental" or "off by default" on opt-in features such as content \
pacing, on-demand scene idle and drawing only the visible part of cropped scenes, \
and on the animated lock screen. Native Metal is \
the only scene renderer, not an option, and the app's own video players are the \
only way a video wallpaper plays (a format they cannot play is refused with its \
format named), not an option either. Every language keeps \
the same qualifier: optional / 可选 / 선택 사항, experimental / 实验性 / 실험적, \
off by default / 默认关闭 / 기본적으로 꺼짐.
- commits: every bullet names the commits it describes, by the short hash each commit \
line of the user turn starts with, at least one. A bullet that merges several commits \
names all of them. Name only commits of this release. The summary names none.

Reply with only a JSON object, no prose and no code fence, with exactly these keys:
{"summary": {"english": string, "chinese": string, "korean": string}, "highlights": [BULLET], "breaking": [BULLET], "new": [BULLET], "improved": [BULLET], "fixed": [BULLET]}
where each BULLET is {"english": string, "chinese": string, "korean": string, "commits": [string]}.
Use an empty list for a section with nothing in it. Do not write headings, links, \
issue numbers or hashes into the text; the script adds them from commits."""


class NotesError(Exception):
    """A condition that stops note generation; the message is the whole report."""


class Change(NamedTuple):
    """One commit, already classified for the section it belongs to.

    `sha` is the full hash when it comes from git; `closes` holds the issue numbers the
    commit message closes.
    """

    group: str
    scope: str
    subject: str
    sha: str
    closes: tuple = ()


class Commit(NamedTuple):
    """One commit of the range: full and abbreviated hash, subject, body and author address."""

    sha: str
    short: str
    subject: str
    body: str
    email: str = ""


class Bullet(NamedTuple):
    """One model-written change: its text per language and the commits it describes."""

    texts: dict
    commits: tuple


class Language(NamedTuple):
    """One language of the notes: everything that differs from one language block to the next.

    `code` is the model's JSON key and the key of every language-keyed dict. `block` is the
    `###` heading the language's notes stand under. `suffix` is what the file names of its
    banner and developer's note take after `x.y.z`. `script` proves a text is written in it.
    `headings` names the `####` categories, conventional-changelog's names: the model writes
    the first five; performance and other appear only in commit listings and older sections.
    """

    code: str
    block: str
    suffix: str
    script: re.Pattern
    headings: dict
    developer_note: str
    nothing_since: str
    nothing_at_all: str
    thanks: str
    separator: str
    final_separator: str

    def nothing_to_say(self, previous):
        """What stands in for the notes of a range with no user-visible change."""
        return self.nothing_since.format(previous=previous) if previous else self.nothing_at_all

    def thanks_line(self, logins):
        """The sentence the block ends with when outside contributors are in the range."""
        if not logins:
            return None
        *others, last = (f"[@{login}](https://github.com/{login})" for login in logins)
        names = f"{self.separator.join(others)}{self.final_separator}{last}" if others else last
        return self.thanks.format(names=names)


ENGLISH = Language(
    code="english",
    block="English",
    suffix="",
    script=re.compile(r"[A-Za-z]"),
    headings={**dict(MODEL_SECTIONS), "performance": "Performance Improvements", "other": "Other Changes"},
    developer_note="A note from the developer",
    nothing_since="No user-visible changes since `{previous}`.",
    nothing_at_all="No user-visible changes in this history.",
    thanks="Thanks to {names} for contributing to this release.",
    separator=", ",
    final_separator=" and ",
)
CHINESE = Language(
    code="chinese",
    block="简体中文",
    suffix=".zh-Hans",
    script=re.compile(r"[\u4e00-\u9fff]"),
    headings={
        "highlights": "亮点",
        "breaking": "不兼容变更",
        "new": "新功能",
        "improved": "改进",
        "fixed": "问题修复",
        "performance": "性能改进",
        "other": "其他变更",
    },
    developer_note="开发者的话",
    nothing_since="自 `{previous}` 以来没有用户能察觉的变化。",
    nothing_at_all="这段历史里没有用户能察觉的变化。",
    thanks="感谢 {names} 为本版本做出的贡献。",
    separator="、",
    final_separator=" 和 ",
)
KOREAN = Language(
    code="korean",
    block="한국어",
    suffix=".ko",
    script=re.compile(r"[\u1100-\u11ff\u3130-\u318f\uac00-\ud7af]"),
    headings={
        "highlights": "주요 변경 사항",
        "breaking": "호환되지 않는 변경 사항",
        "new": "새로운 기능",
        "improved": "개선 사항",
        "fixed": "버그 수정",
        "performance": "성능 개선",
        "other": "기타 변경 사항",
    },
    developer_note="개발자의 말",
    nothing_since="`{previous}` 이후 사용자에게 표시되는 변경 사항이 없습니다.",
    nothing_at_all="이 기록에는 사용자에게 표시되는 변경 사항이 없습니다.",
    thanks="이번 릴리스에 기여해 주신 {names} 님께 감사드립니다.",
    separator=", ",
    final_separator=", ",
)
# The order of the language blocks in a section. A translation without its own banner shares English's.
LANGUAGES = (ENGLISH, CHINESE, KOREAN)
BY_CODE = {language.code: language for language in LANGUAGES}


def git(*args, cwd=ROOT):
    result = subprocess.run(["git", *map(str, args)], cwd=cwd, capture_output=True, text=True)
    if result.returncode != 0:
        raise NotesError(f"git {' '.join(map(str, args))} failed: {result.stderr.strip() or result.stdout.strip()}")
    return result.stdout


def version_key(value):
    match = VERSION_TAG.match(value.strip())
    if not match:
        raise NotesError(f"Not an x.y.z version: {value!r}")
    return tuple(int(part) for part in match.groups())


def display_version(value):
    return ".".join(str(part) for part in version_key(value))


def repository(cwd=ROOT):
    """`owner/repo` from the GitHub origin remote, or None when there is no usable one."""
    try:
        url = git("config", "--get", "remote.origin.url", cwd=cwd).strip()
    except NotesError:
        return None
    match = REMOTE_SLUG.search(url)
    return match.group("slug") if match else None


def current_version(project=PROJECT_YML):
    match = MARKETING_VERSION.search(Path(project).read_text(encoding="utf-8"))
    if not match:
        raise NotesError(f"No MARKETING_VERSION in {project}")
    return match.group(1)


def deployment_target(project=PROJECT_YML):
    match = DEPLOYMENT_TARGET.search(Path(project).read_text(encoding="utf-8"))
    return match.group(1) if match else None


def version_tags(cwd=ROOT):
    """Every `vx.y.z` tag, oldest version first."""
    tags = [tag for tag in git("tag", "--list", "v*", cwd=cwd).split() if VERSION_TAG.match(tag)]
    return sorted(tags, key=version_key)


def is_ancestor(candidate, revision, cwd=ROOT):
    result = subprocess.run(["git", "merge-base", "--is-ancestor", candidate, revision], cwd=cwd, capture_output=True, text=True)
    return result.returncode == 0


def previous_tag(version, revision, cwd=ROOT, tags=None):
    """The newest released version below `version` that `revision` descends from."""
    target = version_key(version)
    for tag in reversed(tags if tags is not None else version_tags(cwd)):
        if version_key(tag) >= target:
            continue
        if is_ancestor(tag, revision, cwd):
            return tag
    return None


def commits(previous, revision, cwd=ROOT):
    """A `Commit` for every non-merge commit in the range, newest first."""
    span = f"{previous}..{revision}" if previous else revision
    raw = git("log", "--no-merges", f"--format=%H{FIELD}%h{FIELD}%ae{FIELD}%s{FIELD}%b{RECORD}", span, cwd=cwd)
    for record in raw.split(RECORD):
        record = record.strip("\n")
        if not record:
            continue
        sha, short, email, subject, body = record.split(FIELD, 4)
        yield Commit(sha, short, subject, body, email)


def closing_refs(message):
    """Issue numbers a commit message closes with GitHub's keywords, ascending."""
    return tuple(sorted({int(number) for number in CLOSING_REF.findall(message or "")}))


def sentence(text):
    """A bullet reads as a sentence: no trailing period, leading capital, one line long.

    A commit message that ran to a paragraph would otherwise widen the whole section;
    the linked commit still carries every word.
    """
    text = " ".join(text.split()).rstrip(".").strip()
    if len(text) > SUBJECT_LIMIT:
        head = text[:SUBJECT_LIMIT].rsplit(" ", 1)[0].rstrip(",;:—-")
        text = f"{head}…"
    return text[:1].upper() + text[1:] if text else text


def classify(sha, subject, body=""):
    """The change a commit contributes, or None when it only records the release itself."""
    if BUMP_COMMIT.match(subject.strip()):
        return None
    closes = closing_refs(f"{subject}\n{body or ''}")
    match = CONVENTIONAL.match(subject.strip())
    if not match:
        return Change("other", "", sentence(subject), sha, closes)
    breaking = bool(match.group("breaking")) or bool(BREAKING_BODY.search(body or ""))
    group = "breaking" if breaking else GROUPS.get(match.group("type"), "other")
    return Change(group, (match.group("scope") or "").strip(), sentence(match.group("subject")), sha, closes)


def release_commits(previous, revision, cwd=ROOT):
    """`(Commit, Change)` for every commit of the range but CI's bump commit, newest first."""
    for entry in commits(previous, revision, cwd):
        change = classify(entry.sha, entry.subject, entry.body)
        if change is not None:
            yield entry, change


def changes(previous, revision, cwd=ROOT):
    return [change for _, change in release_commits(previous, revision, cwd)]


def group_changes(collected):
    """Section key -> its bullets, newest first, each a list of the changes it stands for.

    Repeated wording collapses into one bullet that links every commit behind it.
    """
    grouped = {}
    bullets = {}
    for change in collected:
        key = (change.group, change.scope, change.subject.lower())
        if key in bullets:
            bullets[key].append(change)
            continue
        bullets[key] = [change]
        grouped.setdefault(change.group, []).append(bullets[key])
    return grouped


def issue_link(number, repo=None):
    return f"[#{number}](https://github.com/{repo}/issues/{number})" if repo else f"#{number}"


def commit_link(sha, repo=None):
    short = sha[:SHORT_HASH]
    return f"[{short}](https://github.com/{repo}/commit/{sha})" if repo else short


def link_suffix(shas, closes, repo=None):
    """What every bullet ends with, in every language: ` (closes [#N](…)) ([abc1234](…))`.

    The issues part appears only when one of the commits closes an issue.
    """
    suffix = ""
    issues = sorted(set(closes))
    if issues:
        suffix += " (" + ", ".join(f"closes {issue_link(number, repo)}" for number in issues) + ")"
    shas = list(dict.fromkeys(shas))
    if shas:
        suffix += " (" + ", ".join(commit_link(sha, repo) for sha in shas) + ")"
    return suffix


def bullet(changes_behind, repo=None):
    """One listed bullet for the changes that share its wording; a single Change works too."""
    if isinstance(changes_behind, Change):
        changes_behind = [changes_behind]
    first = changes_behind[0]
    scope = f"**{first.scope}** — " if first.scope else ""
    closes = [number for change in changes_behind for number in change.closes]
    return f"- {scope}{first.subject}{link_suffix([change.sha for change in changes_behind], closes, repo)}"


def github_author(repo, sha, token):
    """`(login, type)` GitHub records as the author of `sha`, or None when the address
    links no account or GitHub does not know the commit (one not pushed yet)."""
    request = urllib.request.Request(f"{GITHUB_API}/repos/{repo}/commits/{sha}", headers={
        "accept": "application/vnd.github+json",
        "authorization": f"Bearer {token}",
        "user-agent": USER_AGENT,
        "x-github-api-version": "2022-11-28",
    })
    try:
        with urllib.request.urlopen(request, timeout=GITHUB_TIMEOUT) as response:
            author = json.load(response).get("author") or {}
    except urllib.error.HTTPError as error:
        error.close()
        if error.code in (404, 422):
            return None
        raise NotesError(f"GitHub refused to name the author of {sha[:SHORT_HASH]} (HTTP {error.code})") from None
    except (urllib.error.URLError, OSError, ValueError) as error:
        raise NotesError(f"Could not ask GitHub who wrote {sha[:SHORT_HASH]}: {getattr(error, 'reason', error)}") from None
    return (author["login"], author.get("type")) if author.get("login") else None


class AuthorDirectory:
    """The GitHub login behind each author address of a range, found once per address.

    A GitHub noreply address names its login. Any other address is looked up with
    `lookup(sha)`, GitHub's record of a commit, when there is a lookup; a bot or an address
    GitHub links to no account gives None. The answer for an address's first commit stands
    for every later commit from it, whatever the case of the address.
    """

    def __init__(self, lookup=None):
        self.lookup = lookup
        self.logins = {}

    @classmethod
    def for_repository(cls, repo, environ=None, lookup=None):
        """The directory of a run: `lookup` when one is given, else GitHub's record when
        RELEASE_NOTES_GITHUB_TOKEN is set and the repository is known, else none."""
        if lookup is not None:
            return cls(lookup)
        environ = os.environ if environ is None else environ
        token = environ.get(GITHUB_TOKEN_VARIABLE, "").strip()
        if not (token and repo):
            return cls()
        return cls(lambda sha: github_author(repo, sha, token))

    def login(self, entry):
        """The login of `entry`'s author, or None."""
        address = entry.email.strip()
        if address.lower() not in self.logins:
            self.logins[address.lower()] = self.find(address, entry.sha)
        return self.logins[address.lower()]

    def find(self, address, sha):
        """The login a noreply `address` names, else the one GitHub records for the commit `sha`."""
        noreply = NOREPLY.match(address)
        if noreply:
            return noreply.group("login")
        if not (self.lookup and address):
            return None
        author = self.lookup(sha)
        return author[0] if author and author[1] != "Bot" else None


def is_outside(login):
    """A login a release thanks: a GitHub account name that is not a maintainer's."""
    return bool(login and LOGIN.match(login)) and login.lower() not in MAINTAINERS


def outside_contributors(entries, directory):
    """The GitHub logins a release thanks, in the order of their first commit (oldest first).

    A commit's author counts by the login `directory` finds for its address; a co-author
    only by a noreply address. Maintainers and bots are left out, and so is anyone
    without a login. A login is thanked once, as it was first written.
    """
    logins = []
    for entry in reversed(list(entries)):
        co_authors = (NOREPLY.match(match.group("email").strip()) for match in CO_AUTHOR.finditer(entry.body or ""))
        logins += [directory.login(entry), *(noreply.group("login") for noreply in co_authors if noreply)]
    thanked = {}
    for login in filter(is_outside, logins):
        thanked.setdefault(login.lower(), login)
    return tuple(thanked.values())


def compare_url(previous, tag, repo):
    """The comparison with the previous version, or the commit list of a first release."""
    if not repo:
        return None
    if previous:
        return f"https://github.com/{repo}/compare/{previous}...{tag}"
    return f"https://github.com/{repo}/commits/{tag}"


def banner_path(version, root=ROOT, language=ENGLISH):
    """A language's banner picture relative to `root`, as a POSIX path, or None.

    A language without its own picture shares the English one.
    """
    for suffix in dict.fromkeys((language.suffix, ENGLISH.suffix)):
        for kind in BANNER_TYPES:
            candidate = BANNERS / f"{display_version(version)}{suffix}{kind}"
            if (Path(root) / candidate).is_file():
                return candidate.as_posix()
    return None


def banner_line(version, root=ROOT, language=ENGLISH):
    """The image line a language block opens with when the version has a banner, or None."""
    path = banner_path(version, root, language)
    return f"![{APPLICATION} {display_version(version)}]({path})" if path else None


def banner_names(version):
    """Every banner file name a section of `version` may point at."""
    number = display_version(version)
    return {(BANNERS / f"{number}{language.suffix}{kind}").as_posix()
            for language in LANGUAGES for kind in BANNER_TYPES}


def plain_paragraphs(path, root):
    """A developer's note as its paragraphs, each on one line with a blank line between them.

    The note is prose, so it may not open a heading, a list, a picture or the boundary
    marker, any of which would change how the section is read.
    """
    paragraphs = [" ".join(chunk.split()) for chunk in re.split(r"\n[ \t]*\n", path.read_text(encoding="utf-8"))]
    paragraphs = [paragraph for paragraph in paragraphs if paragraph]
    for paragraph in paragraphs:
        if paragraph.startswith(("#", "- ", "* ", "![", "**Full changelog**")) or "<!--" in paragraph:
            raise NotesError(f"The developer's note {path.relative_to(root).as_posix()} must be plain "
                             f"paragraphs, not {paragraph[:40]!r}")
    return "\n\n".join(paragraphs)


def developer_notes(version, root=ROOT):
    """The version's note from the developer in every language, one paragraph per line, or None.

    The note is all three files or none: a language without its own would read another's.
    """
    number = display_version(version)
    paths = {language.code: Path(root) / DEVELOPER_NOTES / f"{number}{language.suffix}.md" for language in LANGUAGES}
    present = {code for code, path in paths.items() if path.is_file()}
    if not present:
        return None
    if len(present) != len(paths):
        missing = ", ".join(paths[code].relative_to(root).as_posix() for code in paths if code not in present)
        raise NotesError(f"The developer's note of {number} is missing {missing}")
    notes = {code: plain_paragraphs(path, root) for code, path in paths.items()}
    require_translations(notes, f"developer's note of {number}")
    return notes


def install_footer(version, target=None, built_from=None):
    """The part of the release body that belongs to the web page, not to the app.

    The marker is the contract with the in-app updater: everything after it is
    download instructions the app already knows, so its "What's new" card stops there.

    `built_from` names the revision the image was built from. The build provenance
    attestation cannot: its SLSA predicate records the revision that triggered the
    workflow run, which for a CI-produced tag is the push that asked for the bump,
    not the bump commit the tag points at. This line is checkable —
    `git rev-parse <tag>^{commit}` must equal it.
    """
    image = dmg.image_name(display_version(version))
    tag = f"v{display_version(version)}"
    requirement = f"Apple silicon (arm64), macOS {target} or later." if target else "Apple silicon (arm64)."
    lines = [
        NOTES_END,
        "",
        "### Install",
        "",
        f"1. Download `{image}` and open it.",
        f"2. Drag {APPLICATION} onto the Applications folder in the window that opens. In-app updates",
        "   replace a copy in `/Applications` or `~/Applications` and nowhere else.",
        "3. Open it. The app is signed with the project's Developer ID and notarized by Apple, so it",
        "   opens on its first launch without a trip to System Settings.",
        "",
        "### Verify the download",
        "",
        "```sh",
        f"shasum -a 256 -c {image}.sha256",
        "```",
        "",
        requirement,
    ]
    if built_from:
        lines += ["", f"Built from `{tag}` at `{built_from}` (`git rev-parse {tag}^{{commit}}` must match)."]
    return "\n".join(lines)


def release_body(notes, release, built_from=None, compare=None):
    """What GitHub shows: the banner, English notes, the compare link, then the install footer.

    `compare` is the comparison the version's changelog heading links; notes recorded
    in the older layout carry it as a `**Full changelog**` line instead.
    The banner is read from the version's tag, because the page is not served from the
    repository; without a repository there is no address for it, and it is left out.
    """
    validated = require_localized_notes(notes, release.version).split(NOTES_END, 1)[0]
    english = language_blocks(validated)[ENGLISH.code]

    def published(match):
        if not release.repo:
            return ""
        address = f"https://raw.githubusercontent.com/{release.repo}/v{display_version(release.version)}/{match.group('path')}"
        return f"![{match.group('alt')}]({address})"

    english = BANNER.sub(published, english)
    parts = [f"### {ENGLISH.block}\n\n{english.strip()}"]
    if compare:
        parts.append(f"**Full changelog**: {compare}")
    else:
        parts.extend(line for line in validated.splitlines()
                     if line.startswith("**Full changelog**:") and line not in english.splitlines())
    parts.append(install_footer(release.version, deployment_target(), built_from))
    return "\n\n".join(parts) + "\n"


def render(release, collected, thanks=()):
    """The listed notes for one version: an English block of `####` categories, an
    internal-work count and the thanks line. The section heading carries the compare link."""
    grouped = group_changes(collected)
    parts = []
    for key, category in SECTIONS:
        entries = grouped.get(key)
        if not entries:
            continue
        heading = ENGLISH.headings[category]
        parts.append(f"#### {heading}\n\n" + "\n".join(bullet(entry, release.repo) for entry in entries))
    internal = len(grouped.get("internal", ()))
    if not parts:
        parts.append(ENGLISH.nothing_to_say(release.previous))
    elif internal:
        noun = "commit" if internal == 1 else "commits"
        parts.append(f"Plus {internal} documentation, test and tooling {noun}.")
    if thanks:
        parts.append(ENGLISH.thanks_line(thanks))
    return f"### {ENGLISH.block}\n\n" + "\n\n".join(parts).strip() + "\n"


# --- Written by the release-notes model ---------------------------------------------


def model_settings(environ=None):
    """`(messages URL, model, key)`; a missing key stops the run before any request."""
    environ = os.environ if environ is None else environ
    key = environ.get(API_KEY_VARIABLE, "").strip()
    if not key:
        raise NotesError(f"{API_KEY_VARIABLE} is not set; --ai needs the release-notes model's key (docs/release.md)")
    base = (environ.get(API_BASE_VARIABLE, "").strip() or API_BASE).rstrip("/")
    url = base + ("/messages" if base.endswith("/v1") else "/v1/messages")
    return url, environ.get(MODEL_VARIABLE, "").strip() or MODEL, key


def body_parts(body):
    """`(text, [(subject, body, internal), ...])`: a commit body without its trailers.

    A squash merge's body lists the commits it merged, each as a `* type(scope): subject`
    line followed by that commit's body; those come back one by one, and `text` is what
    precedes the first. Any other body is all `text`.
    """
    def tidy(text):
        return re.sub(r"\n{3,}", "\n\n", text).strip()

    text, *squashed = SQUASHED.split(TRAILER.sub("", body))
    parts = []
    for part in squashed:
        subject, _, rest = part.partition("\n")
        subject = " ".join(subject.split())
        match = CONVENTIONAL.match(subject)
        parts.append((subject, tidy(rest), bool(match) and GROUPS.get(match.group("type")) == "internal"))
    return tidy(text), parts


def is_feature_release(version, previous=None):
    """The first release of a minor or major version, the ones that get highlights.

    That is `x.y.0`, or a later patch whose notes start below `x.y`: one that replaces an
    `x.y.0` that was tagged but never published, so nobody saw that version's highlights.
    """
    major, minor, patch = version_key(version)
    if patch == 0:
        return True
    return previous is not None and version_key(previous)[:2] < (major, minor)


class BodyBudget:
    """The room one prompt has left for commit bodies.

    A body is cut at BODY_LIMIT before it is charged, and one that starts while any room
    is left is read whole, so the bodies of a prompt can pass BODIES_BUDGET by one body.
    """

    def __init__(self, remaining):
        self.remaining = remaining

    def lines(self, text, indent):
        """The rows of a body behind `indent`; none for an empty body or a spent budget."""
        if not text or self.remaining <= 0:
            return []
        if len(text) > BODY_LIMIT:
            text = text[:BODY_LIMIT].rstrip() + "…"
        self.remaining -= len(text)
        return [f"{indent}{row}".rstrip() for row in text.splitlines()]


def commit_lines(entry, budget):
    """One commit of the prompt: its hash and subject, then its body, or the commits a
    squash merge lists, each with its own body. Internal work brings its subject only."""
    sha, subject, body, internal = entry
    lines = [f"* {sha} {subject}"]
    if internal:
        return lines
    text, squashed = body_parts(body)
    lines += budget.lines(text, "    ")
    for part_subject, part_body, part_internal in squashed:
        lines.append(f"    * {part_subject}")
        if not part_internal:
            lines += budget.lines(part_body, "      ")
    return lines


def model_prompt(version, previous, entries):
    """The user turn: the release, then its commits newest first.

    `entries` holds `(short hash, subject, body, internal)`; the model cites the hash.
    Internal commits bring only their
    subject, which is enough to leave them out; the others bring their body too, cut
    at BODY_LIMIT, until BODIES_BUDGET characters of bodies are spent. A squash merge
    brings every commit it lists the same way, so a long one loses none of them.
    """
    since = f"since {previous}" if previous else "from the start of the history"
    noun = "commit" if len(entries) == 1 else "commits"
    lines = [f"WallpaperMachine {display_version(version)}: {len(entries)} {noun} {since}, newest first."]
    if is_feature_release(version, previous):
        lines.append("This is a feature release: write its highlights.")
    else:
        lines.append("This is a patch release: leave highlights empty.")
    lines.append("")
    budget = BodyBudget(BODIES_BUDGET)
    for entry in entries:
        lines += [*commit_lines(entry, budget), ""]
    return "\n".join(lines).rstrip() + "\n"


def refusal(error):
    """What the gateway answered a refused request with: its own message, or the start of the body."""
    detail = error.read().decode("utf-8", errors="replace").strip()
    try:
        return json.loads(detail)["error"]["message"]
    except (ValueError, KeyError, TypeError):
        return detail[:300]


def stream(url, key, payload):
    """POST a streaming Messages API request; the server-sent event lines of the reply."""
    request = urllib.request.Request(url, data=json.dumps(payload).encode(), method="POST", headers={
        "content-type": "application/json",
        "accept": "text/event-stream",
        "anthropic-version": "2023-06-01",
        "x-api-key": key,
        "user-agent": USER_AGENT,
    })
    started = time.monotonic()
    try:
        with urllib.request.urlopen(request, timeout=READ_TIMEOUT) as response:
            for raw in response:
                if time.monotonic() - started > DEADLINE:
                    raise NotesError(f"The release-notes model had not finished after {DEADLINE} seconds")
                yield raw.decode("utf-8", errors="replace").rstrip("\r\n")
    except urllib.error.HTTPError as error:
        raise NotesError(f"The release-notes model refused the request (HTTP {error.code}): {refusal(error)}") from None
    except (urllib.error.URLError, OSError) as error:
        raise NotesError(f"Could not reach the release-notes model at {url}: {getattr(error, 'reason', error)}") from None


def failure(event):
    """What an error event of the reply says went wrong: its error's message, else the error's
    type, else the whole event."""
    error = event.get("error") or {}
    return error.get("message") or error.get("type") or event


def events(lines):
    """The events of a server-sent reply: the JSON of every `data:` line but the closing `[DONE]`.
    An error event stops the run with what it says went wrong."""
    for line in lines:
        if not line.startswith("data:"):
            continue
        data = line[5:].strip()
        if data == "[DONE]":
            continue
        try:
            event = json.loads(data)
        except ValueError:
            raise NotesError(f"The release-notes model sent an unreadable event: {data[:120]!r}") from None
        if event.get("type") == "error":
            raise NotesError(f"The release-notes model failed: {failure(event)}")
        yield event


def streamed_text(lines):
    """The text of a streamed Messages API reply. Thinking blocks and pings are skipped;
    an error event or a reply cut off at the token limit stops the run."""
    text = []
    stop = None
    for event in events(lines):
        kind = event.get("type")
        if kind == "content_block_delta" and event.get("delta", {}).get("type") == "text_delta":
            text.append(event["delta"].get("text", ""))
        elif kind == "message_delta":
            stop = event.get("delta", {}).get("stop_reason") or stop
    if stop == "max_tokens":
        raise NotesError(f"The release-notes model ran out of its {MAX_TOKENS} output tokens before it finished")
    return "".join(text)


def plain_line(text):
    """One line of prose: whitespace collapsed, no list or heading marker. The
    release-notes boundary comment would end the in-app card early, so HTML comments
    are refused."""
    line = re.sub(r"^(?:[-*•]|#+)\s+", "", " ".join(text.split()))
    if "<!--" in line or "-->" in line:
        raise NotesError(f"The release-notes model wrote an HTML comment into the notes: {line[:120]!r}")
    return line


def language_text(value, label):
    """One required string. A missing or non-text language stops the run."""
    if not isinstance(value, str):
        raise NotesError(f"The release-notes model's {label} is not text")
    return plain_line(value)


def require_translations(texts, label):
    """Every expected language is present and uses its script, without copied translations."""
    if not all(texts.values()):
        raise NotesError(f"Release notes {label} are missing a language")
    for code, text in texts.items():
        if not BY_CODE[code].script.search(text):
            raise NotesError(f"Release notes {label} are not {code}: {text[:80]!r}")
    if len(set(texts.values())) != len(texts):
        raise NotesError(f"Release notes {label} repeat a language as another translation")


def parse_translations(value, label, extra=()):
    """A language-keyed string object, or None when all three translations are empty.

    `extra` names the other keys the object must carry; they are not read here.
    """
    if not isinstance(value, dict) or set(value) != set(BY_CODE) | set(extra):
        fields = "english, chinese and korean text" + "".join(f" and {name}" for name in extra)
        raise NotesError(f"The release-notes model's {label} must be {fields}")
    texts = {code: language_text(value[code], f"{label}.{code}").rstrip(".。") for code in BY_CODE}
    if not any(texts.values()):
        return None
    require_translations(texts, label)
    return texts


def resolve_citation(cited, available, label):
    """The one commit of `available` whose hash starts with `cited`; a value that is no hash,
    or a hash that matches no commit or more than one, stops the run."""
    prefix = cited.strip().lower() if isinstance(cited, str) else ""
    if not re.fullmatch(r"[0-9a-f]{4,40}", prefix):
        raise NotesError(f"The release-notes model's {label}.commits holds {cited!r}, not a commit hash")
    matches = [entry for entry in available if entry.sha.lower().startswith(prefix)]
    if len(matches) != 1:
        problem = "matches no commit of this release" if not matches else "names more than one commit"
        raise NotesError(f"The release-notes model's {label}.commits: {cited!r} {problem}")
    return matches[0]


def cited_commits(value, available, label):
    """The commits a bullet names, resolved against the range, in the order given.

    Each entry is a hash prefix of a commit in `available`; an empty or non-list value
    stops the run. A commit named twice is kept once, where it was first named.
    """
    if not isinstance(value, list) or not value:
        raise NotesError(f"The release-notes model's {label}.commits must list the commits the bullet describes")
    resolved = []
    for cited in value:
        commit = resolve_citation(cited, available, label)
        if commit not in resolved:
            resolved.append(commit)
    return tuple(resolved)


def decode_reply(text):
    """The JSON object the model replied with, in a code fence or not, holding nothing but
    the summary and the sections."""
    reply = text.strip()
    fenced = re.fullmatch(r"```(?:json)?\s*(.*?)\s*```", reply, re.DOTALL)
    if fenced:
        reply = fenced.group(1)
    try:
        data = json.loads(reply)
    except ValueError:
        raise NotesError(f"The release-notes model did not reply with JSON: {text.strip()[:200]!r}") from None
    keys = {"summary", *(key for key, _ in MODEL_SECTIONS)}
    if not isinstance(data, dict) or set(data) - keys:
        raise NotesError(f"The release-notes model replied with unexpected fields: {text.strip()[:200]!r}")
    return data


def parse_bullets(key, items, available):
    """The bullets of one section, each with the commits it cites. A bullet whose
    translations are all empty is left out, after its citations are checked."""
    if not isinstance(items, list):
        raise NotesError(f"The release-notes model's {key!r} is not a list of translated bullets")
    bullets = []
    for index, item in enumerate(items):
        label = f"{key}[{index}]"
        translations = parse_translations(item, label, extra=("commits",))
        cited = cited_commits(item["commits"], available, label)
        if translations:
            bullets.append(Bullet(translations, cited))
    return bullets


def parse_notes(text, available=()):
    """The model's JSON reply as language-keyed summary and section bullets, checked.

    Missing sections are empty. Summary and every bullet require English, Simplified
    Chinese and Korean strings; a missing language or incorrect script stops the run.
    Every bullet names the commits of `available` it describes.
    """
    data = decode_reply(text)
    parsed = parse_translations(data.get("summary"), "summary")
    notes = {"summary": parsed or {code: "" for code in BY_CODE}}
    for key, _ in MODEL_SECTIONS:
        notes[key] = parse_bullets(key, data.get(key) or [], available)
    return notes


def empty_notes():
    return {"summary": {code: "" for code in BY_CODE}, **{key: [] for key, _ in MODEL_SECTIONS}}


def bullet_suffix(item, repo=None):
    """The issue and commit links a model-written bullet ends with."""
    closes = [number for entry in item.commits for number in closing_refs(f"{entry.subject}\n{entry.body}")]
    return link_suffix([entry.sha for entry in item.commits], closes, repo)


class Additions(NamedTuple):
    """What the script writes around the model's words: the banner line each language block
    opens with and its developer's note, both keyed by language code, and the logins every
    block thanks."""

    banners: dict = {}
    developer: dict = {}
    thanks: tuple = ()

    @classmethod
    def read(cls, version, root=ROOT):
        """The banner lines and the developer's note of `version` under `root`, thanking nobody yet."""
        return cls({language.code: banner_line(version, root, language) for language in LANGUAGES},
                   developer_notes(version, root) or {})


def render_language(language, notes, release, additions):
    """One language block: its banner, optional summary and developer's note, then `####`
    categories, or the empty line; then the thanks line when outside contributors are in the range."""
    code = language.code
    banner = additions.banners.get(code)
    note = additions.developer.get(code)
    parts = [banner] if banner else []
    if notes["summary"][code]:
        parts.append(notes["summary"][code])
    if note:
        parts.append(f"#### {language.developer_note}\n\n{note}")
    changes = len(parts)
    for key, _ in MODEL_SECTIONS:
        items = [f"{item.texts[code]}{bullet_suffix(item, release.repo)}" for item in notes[key] if item.texts[code]]
        if items:
            parts.append(f"#### {language.headings[key]}\n\n" + "\n".join(f"- {item}" for item in items))
    if len(parts) == changes and not notes["summary"][code]:
        parts.append(language.nothing_to_say(release.previous))
    if additions.thanks:
        parts.append(language.thanks_line(additions.thanks))
    return f"### {language.block}\n\n" + "\n\n".join(parts)


def render_model_notes(notes, release, additions=Additions()):
    """Trilingual notes: English, 简体中文, then 한국어; categories at `####`.

    `additions` holds the image line each block opens with, its developer's note and the
    logins every block thanks. Every bullet ends with the same issue and commit links in
    all three languages; the compare link belongs to the section heading.
    """
    parts = [render_language(language, notes, release, additions) for language in LANGUAGES]
    return "\n\n".join(parts).strip() + "\n"


def language_blocks(text):
    """Language-keyed spans in English / 简体中文 [/ 한국어] order, or None.

    A trailing compare link (older sections) stays in the final span; prose consumers ignore it.
    Duplicate, unknown or misordered `###` headings are never accepted.
    """
    body = text.split(NOTES_END, 1)[0]
    headings = list(re.finditer(r"^###[ \t]+(.+?)[ \t]*$", body, re.MULTILINE))
    # The app rejects every malformed three-hash line too, not just known headings.
    if len(headings) != len(re.findall(r"^###(?!#).*?$", body, re.MULTILINE)):
        return None
    names = [match.group(1) for match in headings]
    expected = [language.block for language in LANGUAGES]
    if names not in (expected[:2], expected):
        return None
    ends = [match.start() for match in headings[1:]] + [len(body)]
    return {language.code: body[match.end():end] for language, match, end in zip(LANGUAGES, headings, ends)}


def require_own_banners(body, version):
    """Every picture line of the notes is a banner of `version`."""
    for line in body.splitlines():
        if "![" not in line:
            continue
        match = BANNER.fullmatch(line)
        if not match or match.group("path") not in banner_names(version):
            raise NotesError(f"The banner of {display_version(version)} must name its own version in "
                             f"{BANNERS.as_posix()}, not {line!r}.")


def prose(block):
    """What a language block says: headings, the compare link and banner pictures are not
    translated content."""
    return "\n".join(line for line in block.splitlines()
                     if not line.startswith(("#", "**Full changelog**")) and not BANNER.fullmatch(line)).strip()


def localized_blocks(body, version):
    """The language blocks of `version`'s notes, in the shape the app reads: English, then
    Simplified Chinese, then Korean, which notes from KOREAN_NOTES_VERSION must carry."""
    blocks = language_blocks(body)
    if blocks is None:
        raise NotesError(
            "Release notes must be ### English then ### 简体中文 then ### 한국어, "
            "with category headings at #### (legacy sections may omit Korean). "
            "Listed English notes are a developer preview and are not published."
        )
    if version_key(version) >= KOREAN_NOTES_VERSION and KOREAN.code not in blocks:
        raise NotesError(f"Release notes for {display_version(version)} are missing Korean (### 한국어)")
    return blocks


def require_localized_notes(text, version):
    """Bundled notes: ordered language blocks with prose and matching bullet counts.

    Korean is required from KOREAN_NOTES_VERSION. Legacy bilingual sections stay
    valid unchanged; a legacy section may also include Korean. Categories use `####`.
    """
    body = text.split(NOTES_END, 1)[0]
    blocks = localized_blocks(body, version)
    require_own_banners(body, version)
    translated = {code: prose(block) for code, block in blocks.items()}
    require_translations(translated, "recorded notes")
    counts = {len(re.findall(r"^[-*] ", block, re.MULTILINE)) for block in translated.values()}
    if len(counts) != 1:
        raise NotesError("Release notes have different numbers of translated changes")
    return text


def heading_token(line):
    """What a `##` line gives for its version: the link text of `## [x.y.z](<compare link>) (YYYY-MM-DD)`,
    the first word of the older `## x.y.z — YYYY-MM-DD`, or None when the line is neither."""
    if not line.startswith("## "):
        return None
    rest = line[3:].lstrip(" ")
    if not rest.startswith("["):
        return rest.split(" ", 1)[0].strip()
    linked = LINKED_HEADING.match(rest.rstrip("\n"))
    return linked.group("token") if linked else None


def is_version_component(number):
    """One of the three numbers of a version as Swift parses it: ASCII digits, no leading
    zero, within a signed 64-bit integer."""
    if not number.isascii() or not number.isdigit():
        return False
    if len(number) > 1 and number.startswith("0"):
        return False
    return len(number) <= 19 and int(number) <= (1 << 63) - 1


def bundled_heading_version(line):
    """The `x.y.z` `AppReleaseHistory` accepts for this `##` line, or None.

    The heading is `## [x.y.z](<compare link>) (YYYY-MM-DD)`, or the older
    `## x.y.z — YYYY-MM-DD`, whose first token is the version. Swift parses a
    semantic version: optional `v`/`V`, three numeric components, no leading zeros.
    `## Unreleased` and a `## ` line inside notes are not versions.
    """
    token = heading_token(line)
    if token is None:
        return None
    token = token[1:] if token[:1] in "vV" else token
    numbers = token.split(".")
    if len(numbers) != 3 or not all(is_version_component(number) for number in numbers):
        return None
    return tuple(int(number) for number in numbers)


class Sources(NamedTuple):
    """What a run reads besides its range: the repository, the model's transport, the
    environment and GitHub's record of each commit. Tests replace each; the command line
    keeps the defaults."""

    cwd: Path = ROOT
    transport: object = None
    environ: object = None
    lookup: object = None

    def commits(self, release):
        """`(Commit, Change)` for every commit of the release's range but CI's bump commit, newest first."""
        return list(release_commits(release.previous, release.revision, self.cwd))

    def thanks(self, release, entries):
        """The logins the release thanks for `entries`, looked up on GitHub when the run can."""
        return outside_contributors(entries, AuthorDirectory.for_repository(release.repo, self.environ, self.lookup))


def write_with_model(release, sources=Sources()):
    """Notes the release-notes model writes from the commits in the range. A range with
    no commits is reported in all three languages without a request. The model names
    each bullet's commits; their issue and commit links, and the thanks line, are added here."""
    entries = []
    available = []
    for entry, change in sources.commits(release):
        available.append(entry)
        entries.append((entry.short, " ".join(entry.subject.split()), entry.body, change.group == "internal"))
    additions = Additions.read(release.version, sources.cwd)
    if not entries:
        return render_model_notes(empty_notes(), release, additions)
    additions = additions._replace(thanks=sources.thanks(release, available))
    url, model, key = model_settings(sources.environ)
    payload = {
        "model": model,
        "max_tokens": MAX_TOKENS,
        "stream": True,
        "system": SYSTEM_PROMPT,
        "messages": [{"role": "user", "content": model_prompt(release.version, release.previous, entries)}],
    }
    text = streamed_text((sources.transport or stream)(url, key, payload))
    return render_model_notes(parse_notes(text, available), release, additions)


def notes_for(release, ai=False, sources=Sources()):
    if ai:
        return write_with_model(release, sources)
    pairs = sources.commits(release)
    thanks = sources.thanks(release, [entry for entry, _ in pairs])
    return render(release, [change for _, change in pairs], thanks)


def published_notes(release, changelog_text, day, ai=False, sources=Sources()):
    """Localized source notes and the changelog text the update manifest must carry.

    A recorded localized section is returned unchanged and the model is not called.
    A missing section is written once, with `--ai`, and inserted before the build.
    GitHub publishes its English part. English-only history and a `##` heading the
    app cannot parse are refused: neither is kept nor dropped.
    Returns `(notes, changelog_text, generated)`.
    """
    changelog = Changelog.parse(changelog_text or CHANGELOG_PREAMBLE).require_bundled(sources.cwd)
    recorded = changelog.notes(release.version)
    if recorded is not None:
        require_localized_notes(recorded, release.version)
        return recorded, changelog_text, False
    if not ai:
        raise NotesError(
            "Publishing needs localized notes. Listed notes are a developer preview; "
            "pass --ai, or record a ### English / ### 简体中文 / ### 한국어 section first."
        )
    notes = notes_for(release, ai=True, sources=sources)
    require_localized_notes(notes, release.version)
    entry = release.section(day, notes)
    updated = changelog.with_section(release.version, entry).require_bundled(sources.cwd)
    stored = updated.notes(release.version)
    if stored is None or stored.strip() != notes.strip():
        raise NotesError("Generated notes were not stored unchanged in the changelog")
    return stored, updated.text(), True


# --- CHANGELOG.md -------------------------------------------------------------------


def tag_date(tag, cwd=ROOT):
    """The commit date of a tag, or today when the tag does not exist yet."""
    try:
        return git("log", "-1", "--format=%cs", tag, cwd=cwd).strip() or date.today().isoformat()
    except NotesError:
        return date.today().isoformat()


class Release(NamedTuple):
    """The version a run writes notes for, the tag its range starts after (None for the
    whole history), the revision the range ends at and the `owner/repo` its links point into."""

    version: str
    previous: str | None = None
    revision: str | None = None
    repo: str | None = None

    def heading(self, day):
        """`## [x.y.z](<compare link>) (YYYY-MM-DD)`, linking the comparison with `previous`."""
        number = display_version(self.version)
        url = compare_url(self.previous, f"v{number}", self.repo or DEFAULT_REPOSITORY)
        return f"## [{number}]({url}) ({day})"

    def section(self, day, body):
        return f"{self.heading(day)}\n\n{body.strip()}\n\n"


class Section(NamedTuple):
    """One `## ` section of a changelog, from its heading line up to the next, as written.

    `version` is the `x.y.z` `AppReleaseHistory` reads in the heading, or None when it reads none.
    """

    version: tuple | None
    text: str

    @property
    def heading(self):
        return self.text.partition("\n")[0]


class Changelog(NamedTuple):
    """A changelog read once: its preamble, then every `## ` section in order.

    Each part is held exactly as written, so `text()` gives back the bytes it was read from.
    """

    preamble: str
    sections: tuple

    @classmethod
    def parse(cls, text):
        starts = [match.start() for match in re.finditer(r"^## ", text, re.MULTILINE)]
        spans = [text[start:end] for start, end in zip(starts, starts[1:] + [len(text)])]
        sections = tuple(Section(bundled_heading_version(span.partition("\n")[0]), span) for span in spans)
        return cls(text[: starts[0]] if starts else text, sections)

    def text(self):
        return self.preamble + "".join(section.text for section in self.sections)

    def section(self, version):
        """The first section for `version`, or None."""
        target = version_key(version)
        return next((section for section in self.sections if section.version == target), None)

    def notes(self, version):
        """The notes of `version`'s section, without its heading, or None."""
        section = self.section(version)
        return None if section is None else section.text.split("\n", 1)[1].strip() + "\n"

    def compare_link(self, version):
        """The compare link `version`'s section heading carries, or None (older headings carry none)."""
        section = self.section(version)
        linked = section and LINKED_HEADING.match(section.heading[3:].lstrip(" "))
        return linked.group("url") if linked else None

    def with_section(self, version, entry):
        """`entry` in place of any section for the same version, above the first lower one.

        The result is read again from its text, so a `## ` line inside `entry` opens a
        section of its own, which `require_bundled` refuses like any other.
        """
        target = version_key(version)
        kept = [section for section in self.sections if section.version != target]
        index = next((position for position, section in enumerate(kept)
                      if (section.version or (0, 0, 0)) < target), len(kept))
        texts = [section.text for section in kept]
        texts.insert(index, entry)
        return Changelog.parse(self.preamble.rstrip("\n") + "\n\n" + "".join(texts).rstrip("\n") + "\n")

    def versioned(self):
        """Every section in order, each once its heading proves to name an `x.y.z` that no
        section before it names. The app rejects the whole changelog otherwise, so a heading
        that is not a version is never kept and never dropped."""
        seen = set()
        for section in self.sections:
            if section.version is None:
                raise NotesError(
                    f"Changelog heading {section.heading!r} is not a semantic version. "
                    "The app rejects every ## line that is not x.y.z, including ## Unreleased and headings inside notes."
                )
            if section.version in seen:
                raise NotesError(f"Changelog repeats {'.'.join(str(part) for part in section.version)}.")
            seen.add(section.version)
            yield section

    def require_bundled(self, root=ROOT):
        """This changelog, once `AppReleaseHistory` can parse it.

        The update manifest carries the newest sections to the app's update window. Every
        `## ` line is a release heading; one that is not a version fails the whole
        changelog in the app, so publishing must fail here rather than keep or drop it.
        Localized notes are validated against each section's version; every named banner
        must also exist under `root`, where GitHub serves it from.
        """
        for section in self.versioned():
            number = ".".join(str(part) for part in section.version)
            body = section.text.partition("\n")[2]
            require_localized_notes(body, number)
            for match in BANNER.finditer(body):
                if not (Path(root) / match.group("path")).is_file():
                    raise NotesError(f"The banner of {number} is missing: {match.group('path')}")
        return self


def recorded_notes(text, version):
    """The notes of `version`'s section in a changelog, without its heading, or None."""
    return Changelog.parse(text or "").notes(version)


def rebuild_changelog(repo=None, cwd=ROOT, recorded=""):
    """A whole changelog with a section for every version tag, newest first.

    A section `recorded` (the current changelog) already holds is kept word for word,
    so the model's notes survive; the others list their commits. A recorded `##`
    heading that is not `x.y.z` is refused, not dropped. It never calls the
    model: one request per tag would rewrite history nobody asked to change.
    """
    kept = {section.version: section.text.rstrip("\n") + "\n\n" for section in Changelog.parse(recorded or "").versioned()}
    tags = version_tags(cwd)
    if not tags:
        raise NotesError("No vx.y.z tags to build a changelog from.")
    body = CHANGELOG_PREAMBLE
    for position in range(len(tags) - 1, -1, -1):
        tag = tags[position]
        earlier = tags[position - 1] if position else None
        release = Release(tag, earlier, tag, repo)
        body += kept.get(version_key(tag)) or release.section(
            tag_date(tag, cwd), render(release, changes(earlier, tag, cwd)))
    return body.rstrip("\n") + "\n"


def resolve(args):
    """The release this invocation is about: its version, range and repository."""
    version = display_version(args.tag or current_version())
    revision = args.to or f"v{version}"
    repo = args.repository or repository()
    if args.previous is not None:
        earlier = args.previous or None
    else:
        earlier = previous_tag(version, revision)
    return Release(version, earlier, revision, repo)


def read_changelog():
    """CHANGELOG.md as it stands, or the preamble alone while there is none."""
    return CHANGELOG.read_text(encoding="utf-8") if CHANGELOG.exists() else CHANGELOG_PREAMBLE


class Draft(NamedTuple):
    """What one invocation delivers, and what its report line says about the notes: who
    wrote them (`origin`, empty for a listing) and where they came from (`source`) when
    that is not the release's range."""

    body: str
    origin: str = ""
    source: str | None = None


def rebuild(args):
    """--rebuild-changelog: every section of CHANGELOG.md from the version tags, keeping recorded ones."""
    if args.ai:
        raise NotesError("--rebuild-changelog never calls the model: it keeps recorded sections and lists the commits of the rest")
    if not args.apply:
        print(f"{MARK.step} Would rewrite {CHANGELOG.relative_to(ROOT)} from {len(version_tags())} tags; --apply writes it")
        return 0
    recorded = CHANGELOG.read_text(encoding="utf-8") if CHANGELOG.exists() else ""
    rebuilt = rebuild_changelog(args.repository or repository(), recorded=recorded)
    Changelog.parse(rebuilt).require_bundled()
    CHANGELOG.write_text(rebuilt, encoding="utf-8")
    print(f"{MARK.ok} Rewrote {CHANGELOG.relative_to(ROOT)} from {len(version_tags())} tags, keeping recorded sections")
    return 0


def release_page(args, release, day):
    """--release-body: the English part of the version's localized section, which is written
    into CHANGELOG.md first when it is missing."""
    notes, updated, generated = published_notes(release, read_changelog(), day, ai=args.ai)
    if generated:
        CHANGELOG.write_text(updated, encoding="utf-8")
        print(f"{MARK.ok} Wrote localized notes for {release.version} into {CHANGELOG.relative_to(ROOT)} before publish", file=sys.stderr)
    compare = Changelog.parse(updated).compare_link(release.version) or compare_url(release.previous, f"v{release.version}", release.repo)
    body = release_body(notes, release, args.built_from, compare)
    if generated:
        return Draft(body, "written once into CHANGELOG.md")
    return Draft(body, "reused from CHANGELOG.md", "its CHANGELOG.md section")


def changelog_section(args, release, day):
    """The version's section, written by the model with --ai and listed without it. With
    --changelog, CHANGELOG.md is checked before the notes are made and again with the
    section in place, which --apply writes."""
    changelog = Changelog.parse(read_changelog() or CHANGELOG_PREAMBLE)
    if args.changelog:
        changelog.require_bundled()
    notes = notes_for(release, ai=args.ai)
    body = release.section(day, notes)
    if args.changelog:
        require_localized_notes(notes, release.version)
        updated = changelog.with_section(release.version, body).require_bundled()
        if args.apply:
            CHANGELOG.write_text(updated.text(), encoding="utf-8")
            print(f"{MARK.ok} {CHANGELOG.relative_to(ROOT)}: {release.version} — {day}")
        else:
            print(f"{MARK.step} Would write {CHANGELOG.relative_to(ROOT)}: {release.version} — {day}; --apply writes it")
    return Draft(body, "written by the release-notes model" if args.ai else "")


def deliver(args, release, draft):
    """--output gets the draft and a report line on where its notes came from; without it the
    draft goes to stdout, unless --changelog asked for the section to be recorded."""
    if args.output:
        destination = Path(args.output)
        destination.parent.mkdir(parents=True, exist_ok=True)
        destination.write_text(draft.body, encoding="utf-8")
        source = draft.source or f"{release.previous or 'first release'}..{release.revision}"
        writer = f", {draft.origin}" if draft.origin else ""
        print(f"{MARK.ok} Notes for {release.version} ({source}{writer}): {destination}")
    elif not args.changelog:
        sys.stdout.write(draft.body)


def main(argv=None):
    parser = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    parser.add_argument("--tag", help="Version being released; defaults to MARKETING_VERSION in project.yml.")
    parser.add_argument("--to", help="Revision the range ends at; defaults to the version's tag.")
    parser.add_argument("--previous", help="Tag the range starts after; empty string means the whole history.")
    parser.add_argument("--repository", help="owner/repo for commit and compare links; defaults to the origin remote.")
    parser.add_argument("--ai", action="store_true",
                        help=f"Have the release-notes model write English, Simplified Chinese and Korean (needs {API_KEY_VARIABLE}). Without it, commits are listed in English and are not published.")
    parser.add_argument("--release-body", action="store_true",
                        help="The release page: only the English notes from the localized CHANGELOG.md section (generated once when missing), its compare link and the install footer.")
    parser.add_argument("--built-from", help="Revision the disk image was built from; recorded in the footer.")
    parser.add_argument("--output", help="Write the notes here instead of stdout.")
    parser.add_argument("--changelog", action="store_true", help="Write this version's localized section into CHANGELOG.md.")
    parser.add_argument("--rebuild-changelog", action="store_true", help="Rewrite every section of CHANGELOG.md from the version tags, keeping recorded sections.")
    parser.add_argument("--apply", action="store_true", help="Write CHANGELOG.md; without it the planned change is only described.")
    args = parser.parse_args(argv)

    if args.rebuild_changelog:
        return rebuild(args)
    release = resolve(args)
    day = tag_date(f"v{release.version}") if args.to is None else date.today().isoformat()
    if args.changelog and not (args.apply or args.output):
        print(f"{MARK.step} Would write {CHANGELOG.relative_to(ROOT)}: {release.version} — {day}; --apply writes it")
        return 0
    command = release_page if args.release_body else changelog_section
    deliver(args, release, command(args, release, day))
    return 0


if __name__ == "__main__":
    try:
        raise SystemExit(main())
    except NotesError as error:
        print(f"{markers().missing} {error}", file=sys.stderr)
        raise SystemExit(1)
