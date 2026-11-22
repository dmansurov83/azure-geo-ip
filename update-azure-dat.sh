#!/bin/sh
# update-azure-dat.sh - builds a geoip dataset (azure.dat) from Azure Service Tags.
#
# Tag names are uppercased and every run of non-alphanumeric characters is
# replaced by a single dash, prefixed with "AZURE-":
#   AzureCloud          -> AZURE-AZURECLOUD
#   Storage             -> AZURE-STORAGE
#   Sql.WestEurope      -> AZURE-SQL-WESTEUROPE
#
# Examples:
#   ./update-azure-dat.sh                          # all tags -> ./azure.dat
#   ./update-azure-dat.sh --tags 'Sql.*'           # only SQL tags
#   ./update-azure-dat.sh --tags 'Sql.*,Storage.*' # SQL + Storage
#   ./update-azure-dat.sh --file tags.json         # from a local JSON
#   ./update-azure-dat.sh --output /tmp/azure.dat  # explicit output path
#   ./update-azure-dat.sh --srs azure.srs          # also build a sing-box rule-set
#   ./update-azure-dat.sh --srs-dir srs            # ... plus one rule-set per tag
set -eu

SOURCE_URL=${SOURCE_URL:-https://download.microsoft.com/download/7/1/D/71D86715-5596-4529-9B13-DA13A5DE5B63/ServiceTags_Public_latest.json}
TAGS=${TAGS:-*}
OUTPUT=${OUTPUT:-azure.dat}
SRS=${SRS:-}
SRS_DIR=${SRS_DIR:-}
SING_BOX=${SING_BOX:-sing-box}
LOCAL_JSON=

usage() {
	cat <<'EOF'
usage: update-azure-dat.sh [options]

  --file PATH        read a local ServiceTags_Public*.json instead of downloading
  --source URL       alternate ServiceTags URL (default: Microsoft)
  --tags LIST        comma-separated glob list: '*' (default), 'Sql.*',
                     'Sql.*,Storage.WestEurope'
  --output PATH      output .dat path (default: ./azure.dat)
  --srs PATH         also write a sing-box rule-set (Hiddify) to PATH; needs sing-box
  --srs-dir DIR      write one rule-set per Service Tag into DIR
                     (<tag>.srs, e.g. storage-westeurope.srs); needs sing-box
  -h, --help         this help

environment: SOURCE_URL, TAGS, OUTPUT, SRS, SRS_DIR, SING_BOX (sing-box binary, default: sing-box)
EOF
}

while [ $# -gt 0 ]; do
	case $1 in
	--file) LOCAL_JSON=$2; shift 2 ;;
	--source) SOURCE_URL=$2; shift 2 ;;
	--tags) TAGS=$2; shift 2 ;;
	--output) OUTPUT=$2; shift 2 ;;
	--srs) SRS=$2; shift 2 ;;
	--srs-dir) SRS_DIR=$2; shift 2 ;;
	-h | --help) usage; exit 0 ;;
	*) echo "unknown argument: $1" >&2; usage >&2; exit 2 ;;
	esac
done

# Fail before the download: sing-box only compiles the rule-set, the .dat path
# does not need it.
if [ -n "$SRS$SRS_DIR" ] && ! command -v "$SING_BOX" >/dev/null 2>&1; then
	echo "error: sing-box is required for --srs (set SING_BOX to its path)" >&2
	exit 1
fi

TMP=$(mktemp -d "${TMPDIR:-/tmp}/azure-dat.XXXXXX")
trap 'rm -rf "$TMP"' EXIT INT TERM

JSON="$TMP/tags.json"
if [ -n "$LOCAL_JSON" ]; then
	cp "$LOCAL_JSON" "$JSON"
else
	echo "downloading $SOURCE_URL"
	if command -v curl >/dev/null 2>&1; then
		curl -fsSL --max-time 180 "$SOURCE_URL" -o "$JSON"
	elif command -v wget >/dev/null 2>&1; then
		wget -q -O "$JSON" "$SOURCE_URL"
	else
		echo "error: curl or wget is required" >&2
		exit 1
	fi
fi

# --- JSON -> "TAG CIDR" pairs ----------------------------------------------
LC_ALL=C awk -v pat="$TAGS" '
function mktag(n,  t) {
	t = toupper(n)
	gsub(/[^A-Z0-9]+/, "-", t)
	sub(/^-+/, "", t)
	sub(/-+$/, "", t)
	return "AZURE-" t
}
function glob2re(g,  r) {
	r = g
	gsub(/\./, "\\.", r)
	gsub(/\*/, ".*", r)
	gsub(/\?/, ".", r)
	return "^" r "$"
}
BEGIN {
	n = split(pat, pats, ",")
	for (i = 1; i <= n; i++) re[i] = glob2re(pats[i])
}
/^[[:space:]]*"name":/ {
	line = $0
	sub(/.*"name":[[:space:]]*"/, "", line)
	sub(/".*/, "", line)
	want = 0
	for (i = 1; i <= n; i++)
		if (line ~ re[i]) { want = 1; break }
	tag = want ? mktag(line) : ""
	next
}
want && /"addressPrefixes"/ {
	if ($0 ~ /\[[[:space:]]*\]/) { want = 0; next }
	inlist = 1
	next
}
inlist {
	if ($0 ~ /\]/) { inlist = 0; want = 0; next }
	line = $0
	gsub(/[[:space:]",]/, "", line)
	if (line != "")
		print tag "\t" line
}
' "$JSON" | LC_ALL=C sort -u >"$TMP/pairs.txt"

if [ ! -s "$TMP/pairs.txt" ]; then
	echo "error: no Service Tag matched '$TAGS'" >&2
	exit 1
fi

# --- pairs -> protobuf .dat -------------------------------------------------
# GeoIP { string country_code = 1; repeated CIDR cidr = 2; }
# CIDR  { bytes ip = 1; uint32 prefix = 2; }
DAT=$TMP/azure.dat
LC_ALL=C awk -F '\t' '
function put(c) { printf "%c", c }
function putvar(n) { while (n >= 128) { put(n % 128 + 128); n = int(n / 128) } put(n) }
function hex(h,  i, c, v) {
	v = 0
	for (i = 1; i <= length(h); i++) {
		c = index("0123456789abcdef", tolower(substr(h, i, 1))) - 1
		v = v * 16 + c
	}
	return v
}
function put16(g) { v = hex(g); put(int(v / 256)); put(v % 256) }
function put_ip6(a,  left, right, L, R, need, l, r, i) {
	if (match(a, /::/)) {
		left = substr(a, 1, RSTART - 1)
		right = substr(a, RSTART + 2)
	} else {
		left = a
		right = ""
	}
	L = (left == "") ? 0 : split(left, l, ":")
	R = (right == "") ? 0 : split(right, r, ":")
	need = 8 - L - R
	for (i = 1; i <= L; i++) put16(l[i])
	for (i = 0; i < need; i++) { put(0); put(0) }
	for (i = 1; i <= R; i++) put16(r[i])
}
function split_cidr(c,  a, o) {
	split(c, a, "/")
	PREFIX = a[2] + 0
	addrs = a[1]
	if (index(addrs, ":") > 0) { IPLEN = 16; return }
	IPLEN = 4
	split(addrs, o, ".")
	O1 = o[1] + 0; O2 = o[2] + 0; O3 = o[3] + 0; O4 = o[4] + 0
}
function vlen(n) { return n < 128 ? 1 : (n < 16384 ? 2 : 3) }
function reclen(c,  a, l, p) {
	split(c, a, "/")
	l = (index(a[1], ":") > 0 ? 16 : 4)
	p = a[2] + 0
	return 1 + vlen(l + 3 + vlen(p)) + l + 3 + vlen(p)
}
function emit_record(c) {
	split_cidr(c)
	put(18); putvar(IPLEN + 3 + vlen(PREFIX))  # field 2 (cidr), nested length
	put(10); put(IPLEN)                        # field 1 (ip)
	if (IPLEN == 16) put_ip6(addrs)
	else { put(O1); put(O2); put(O3); put(O4) }
	put(16); putvar(PREFIX)                    # field 2 (prefix)
}
function put_header(t) {
	body = 2 + length(t) + bytes[t]
	put(10); putvar(body)       # field 1 (GeoIP), record length
	put(10); put(length(t))     # field 1 (country_code)
	printf "%s", t
}
{
	T[NR] = $1
	C[NR] = $2
}
END {
	for (i = 1; i <= NR; i++) {
		t = T[i]
		if (!(t in bytes)) bytes[t] = 0
		bytes[t] += reclen(C[i])
	}
	cur = ""
	for (i = 1; i <= NR; i++) {
		if (T[i] != cur) { cur = T[i]; put_header(cur) }
		emit_record(C[i])
	}
}
' "$TMP/pairs.txt" >"$DAT"

TAGS_COUNT=$(awk -F '\t' '!seen[$1]++ { n++ } END { print n + 0 }' "$TMP/pairs.txt")
PREFIXES=$(wc -l <"$TMP/pairs.txt")

# --- pairs -> sing-box rule-set (.srs) --------------------------------------
# Hiddify and other sing-box based clients read the compiled rule-set; the JSON
# source form is built here and handed to sing-box, which also normalizes the
# CIDR list. Output is deterministic, so an unchanged dataset keeps its bytes.
SRS_FILE=$TMP/azure.srs
if [ -n "$SRS" ]; then
	LC_ALL=C awk -F '\t' '
	BEGIN { printf "{\"version\":3,\"rules\":[{\"ip_cidr\":[" }
	{ printf "%s\"%s\"", (n++ ? "," : ""), $2 }
	END { print "]}]}" }
	' "$TMP/pairs.txt" >"$TMP/azure.json"
	"$SING_BOX" rule-set compile "$TMP/azure.json" -o "$SRS_FILE"
fi

# One rule-set per tag: rules inside a single rule-set are OR-ed, so a client
# cannot pick one tag out of azure.srs -- it needs its own file.
SRS_TAGS=$TMP/srs
if [ -n "$SRS_DIR" ]; then
	mkdir -p "$SRS_TAGS"
	LC_ALL=C awk -F '\t' -v dir="$SRS_TAGS" '
	function close_tag() {
		if (n) { printf "]}]}" > file; close(file) }
	}
	$1 != tag {
		close_tag()
		tag = $1
		name = tolower(substr(tag, 7))  # drop the AZURE- prefix
		if (name in seen) {
			printf "error: tag names collide on %s\n", name > "/dev/stderr"
			exit 1
		}
		seen[name] = 1
		file = dir "/" name ".json"
		printf "{\"version\":3,\"rules\":[{\"ip_cidr\":[" > file
		n = 0
	}
	{ printf "%s\"%s\"", (n++ ? "," : ""), $2 > file }
	END { close_tag() }
	' "$TMP/pairs.txt"

	for f in "$SRS_TAGS"/*.json; do
		"$SING_BOX" rule-set compile "$f" -o "${f%.json}.srs"
	done
fi

# --- publish ----------------------------------------------------------------
# Each target is replaced only when its bytes differ, so the workflow can tell
# whether anything changed.
publish() {
	if [ -f "$2" ] && cmp -s "$1" "$2" 2>/dev/null; then
		echo "no changes: $2 ($(wc -c <"$2") bytes)"
		return 0
	fi
	mkdir -p "$(dirname "$2")"
	cp "$1" "$2.new"
	mv -f "$2.new" "$2"
	echo "built $2: $(wc -c <"$2") bytes"
}

publish "$DAT" "$OUTPUT"
echo "  tags $TAGS_COUNT, prefixes $PREFIXES"
if [ -n "$SRS" ]; then
	publish "$SRS_FILE" "$SRS"
fi
if [ -n "$SRS_DIR" ]; then
	# Same rule for a whole directory: rewrite what differs and drop files of
	# tags that disappeared, so the folder always matches the current source.
	mkdir -p "$SRS_DIR"
	updated=0
	for f in "$SRS_TAGS"/*.srs; do
		dst="$SRS_DIR/$(basename "$f")"
		if [ -f "$dst" ] && cmp -s "$f" "$dst"; then continue; fi
		cp "$f" "$dst.new"
		mv -f "$dst.new" "$dst"
		updated=$((updated + 1))
	done
	removed=0
	for f in "$SRS_DIR"/*.srs; do
		[ -f "$f" ] || continue
		[ -f "$SRS_TAGS/$(basename "$f")" ] || { rm -f "$f"; removed=$((removed + 1)); }
	done
	echo "built $SRS_DIR: $(ls "$SRS_TAGS"/*.srs | wc -l) rule-sets ($updated updated, $removed removed)"
fi
