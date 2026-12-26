import 'package:baka/source/models/source_rule.dart';

/// Single prompt/validation-facing description of the anx-rule/2 language.
class RuleLanguageSpec {
  RuleLanguageSpec._();

  static final templatePlaceholder = RegExp(
    r'\{([a-zA-Z_][a-zA-Z0-9_]*)(:raw)?\}',
  );

  static const Map<String, String> operations = {
    'template': 'Render a string template with variables.',
    'setVar': 'Store a rendered value in a named variable.',
    'query': 'Read a named query parameter from a URL.',
    'fetch': 'Perform an HTTP request and place its body in current.',
    'follow': 'Resolve and fetch a URL found in current content.',
    'delay': 'Pause execution for a given duration in milliseconds.',
    'select': 'Select HTML with css and extract text/html/attribute.',
    'urlDecode':
        'Decode percent-encoded text; form=true also decodes + as space.',
    'regex': 'Extract a regex capture from current text.',
    'replace': 'Replace literal or regex text in current.',
    'json': 'Decode current text as JSON.',
    'pick': 'Read a list item by its zero-based index, preserving nested JSON.',
    'crypto': 'Apply base64/hash/AES transformations.',
    'baseN': 'Encode or decode using a custom alphabet.',
    'ecPlayer': 'Resolve an EC player payload.',
    'maccmsVerify': 'Complete the supported MacCMS verification flow.',
    'first': 'Try branches in order and keep the first successful branch.',
    'searchList': 'Build Series items from HTML CSS/XPath selectors.',
    'jsonSeries': 'Build Series items from a JSON list.',
    'episodes': 'Build Source and Episode items from HTML.',
    'jsonEpisodes': 'Build Source and Episode items from JSON.',
    'maccmsApiEpisodes':
        'Read episode lines from the object at listPath, or the item at index when listPath selects an array.',
    'videoUrl': 'Extract a playable URL from current content.',
    'hlsManifest':
        'Play a complete VOD media playlist from the response body of a play-stage fetch. Relative resources resolve against the request URL.',
    'setMediaHeaders':
        'Attach media headers and select session cookies (headers, jsonPath, remove, cookieNames, cookiePrefixes).',
    'playerAaaa': 'Parse the common player_aaaa bootstrap object.',
    'playerDecrypt': 'Decrypt the supported player payload.',
    'sniff': 'Use WebView to follow a page and sniff playable media.',
    'hhPlayer': 'Resolve the supported HHPlayer bootstrap API.',
    'torrentRecords': 'Build torrent episodes from supported records.',
    'maccmsSuggest': 'Search through MacCMS suggest endpoints.',
  };

  static String get promptReference {
    final ops = operations.entries
        .map((entry) => '- ${entry.key}: ${entry.value}')
        .join('\n');
    return '''
Format: $kSourceRuleFormatV2
Root fields: id, name, baseUrl, optional iconUrl/description, and pipeline.
Pipeline fields: optional recipes, headers, search, detail, play, useWebview,
directConnection, stayOnSource, mediaValidationTimeoutMs. Set stayOnSource to
true to limit automatic playback recovery to the selected catalog's lines.
Set nativeWebviewUserAgent to true for sites that need the installed browser's
own User-Agent. HTTP fetch and media headers are configured independently.
Each stage is an array of objects
with an op field. Supported recipes: maccms, player_aaaa.

Supported operations:
$ops

For AES-CBC decryption, crypto can read the first 16 decoded input bytes as
the IV with ivPrefix: true. Omit iv and ivRandom when using this option.

Stage flags are optional booleans on play-stage steps (branch steps included):
- proxyMedia: stream HTTP media through the app's network client, preserving
  the source's proxy/DoH/ECH policy as well as Range and HEAD requests for files.
  Also enables materializeHls for complete VOD media playlists.
- materializeHls: serve a complete VOD HLS manifest through the app, so segment
  requests keep the rule's Referer/Cookie headers.
- stripHlsTsPrefix: remove an image/junk prefix before MPEG-TS packets in HLS
  segments. Implies materializeHls, including non-m3u8 playlist endpoints.
  Prefix removal applies to whole segments. Byte-range segments, keys and
  initialization maps retain their original bytes and offsets.
- hlsManifestDecode: decode a binary HLS manifest using a declared map, e.g.
  {scheme: xor, prefix: enc, key: [144,223,214,167,22,76,53], period: 10,
   fallbackIndex: 6, xor: 165, skipBytes: 3, trimPrefixBeforeM3u8: true}.
  This enables materialization and resolves a master to one bitrate variant.
- filterHlsAds: drop HLS segments whose video encoding differs from the rest of
  the playlist, which removes ads spliced into the stream. Implies
  materializeHls; also resolves a master playlist down to one bitrate variant.
- resolveMediaRedirects: follow the media URL redirect chain before playback.
- validateWithCookies: validate the media URL with the play-stage cookies.
- followEmbeddedPlayer: follow embedded iframe players while sniffing.
- stopWhenVisible: optional CSS selector on a video sniff step. End this
  attempt if a matching element is visible in the page.
- playbackKeepAlive: repeat this step's request while the media is playing.
- cookieSession: run the play stage one resolution at a time. Use it when the
  play page issues a single-use playback credential (cookie/session) that a
  concurrent resolution of another episode would invalidate.

The search stage must produce Series results, detail must produce playback
lines and episodes, and play must produce a direct media URL. Prefer generic
operations over inventing a new operation. Never return executable Dart code.
JSON paths and HTML selectors are exact: a missing path or selector does not
trigger a search elsewhere. Use explicit pipe-separated JSON paths or first
branches for known alternatives. An empty JSON path selects the root value.
searchList requires selectors or listXPath. episodes requires listSelectors
or roadsXPath with itemsXPath. A searchList verificationSelector matching the
source's search page offers the user that page for interactive verification.
No site selectors are supplied by the engine;
CSS searchList reads linkSelector (default the row anchor or its a[href]), titleSelector
(default the link text), titleAttr (default text), imageSelector and imageAttr
(default src). An empty field selector reads the list item itself. Missing declared
fields stay empty; the engine does not search other titles or image attributes.
tabSelectors is optional. tabAttr chooses its field (default text); ownText
reads direct text nodes, excluding nested episode counts. Titles are preserved.
Episodes
are numbered in document order unless episodeNumberPattern is declared: its
first capture is the 1-based episode number in href; nonmatching links are skipped.
reverseEpisodes reverses display order and preserves explicitly captured numbers.
Relative links in HTML resolve against the requested page, including WebView pages.
videoUrl prefers HLS among literal media links. It also accepts a standalone
HTTP(S) endpoint with an unrecognized media type. Decode encoded fields with explicit
json/regex, urlDecode, or crypto steps. Playback URL normalization preserves
query values and signatures; extracting a nested player URL requires query.
jsonSeries accepts object rows and array rows; idKey/nameKey/imageKey/urlKey/
descKey are JSON paths (use [0], [1] for array columns). keywordMatch=true
filters names by bidirectional substring; caseSensitive defaults to false.
In detailUrlTemplate, {id} is the transformed ID and {rawId} is the original
ID. Both use normal template encoding. Use {id:raw} or {rawId:raw} for an
unescaped value.
select with all=true returns a list. unique=true removes duplicate values.
To collect multiple HTML pages, first fetch the initial page, then use select
with nextSelector (a CSS selector for a link with href) and optional maxPages
(default 32, range 1..256, including the initial page). Relative links resolve
against each page; repeated URLs stop pagination. Optional headers apply to
subsequent page requests. Without nextSelector only the initial page is read.
jsonEpisodes with episodesPath="" reads a root list, including strings/numbers
as IDs. For object rows, idKey (default id) supplies {id} in both templates.
episodeWhere filters object rows by exact field values (for example
{"status":1}). reverse=true reverses the episode list before numbering, and optional
episodeNameTemplate supplies missing titles using {index} (1-based), {index0}
(0-based), and {id}. Use episodeIdTemplate="{id:raw}" to preserve opaque IDs.
urlDecode reads current text or an input template and fails on malformed escapes.
For form POSTs, decode a percent-encoded token once, store it with setVar, then
use a raw placeholder in fetch.body; the host performs form encoding.
setMediaHeaders can select cookies for the resolved media URL by exact
cookieNames and/or cookiePrefixes. Unspecified selectors persist; [] clears
them. Cookie selection is independent of cookieSession serialization.
timeoutMs bounds both HTML and video sniffing. HTML sniffing has no default
settle delay. readySelector waits for a CSS match before reading the HTML.
Use readyRegex/readyContains for text and rejectContains for exclusions.
Set settleMs only when the site's protocol requires a delay.
''';
  }
}
