#!/usr/bin/env bash
# Lightpath adapter demo: analyze the real Lightwell spring-boot-example
# and answer, for an attested public symbol, "which production entrypoints
# reach it — and with what certainty?"
#
#   ./run-demo.sh
#
# First run fetches and builds two public repositories (the adapter and
# the demo application); later runs are incremental. Artifacts land in
# out/ (gitignored). Requires a JDK 17+, git, and python3; maven is
# bootstrapped automatically if not on PATH.
#
# Environment overrides:
#   ADAPTER_REF  adapter commit (default: the verified pin below)
#   APP_REF      application commit (default: the verified pin below)
#   ADAPTER_DIR  use an existing adapter checkout instead of cloning
#   APP_DIR      use an existing application checkout instead of cloning
set -euo pipefail
cd "$(dirname "$0")"
DEMO=$(pwd)

ADAPTER_REPO="https://github.com/project-lightpath/java-analysis-adapter.git"
# Keep the README's user-guide link pinned to this revision.
ADAPTER_REF="${ADAPTER_REF:-2634cb95748dc426a9f0f9d042155680e0e0d9d6}"
APP_REPO="https://github.com/project-lightpath/tssc-validated-pattern.git"
APP_REF="${APP_REF:-8e2b6d36c08997af42b3fc776e83463f8f52a27f}"
ADAPTER_DIR="${ADAPTER_DIR:-$DEMO/adapter}"
APP_DIR="${APP_DIR:-$DEMO/app}"
APP_MODULE="$APP_DIR/apps/spring-boot-example/application"
OUT="$DEMO/out"
mkdir -p "$OUT"

JAVA_BIN="${JAVA_BIN:-$(command -v java)}"
JAVAC_BIN="${JAVAC_BIN:-$(command -v javac)}"
command -v python3 > /dev/null || { echo "python3 is required" >&2; exit 1; }

fetch_repo() {
  local repo="$1" ref="$2" dir="$3"
  if [ -f "$dir/pom.xml" ] || [ -d "$dir/.git" ]; then
    echo "== using existing checkout: $dir"
    return
  fi
  echo "== fetching $repo @ ${ref:0:12}"
  git init -q "$dir"
  git -C "$dir" fetch --depth 1 "$repo" "$ref"
  git -C "$dir" checkout -q FETCH_HEAD
}

fetch_repo "$ADAPTER_REPO" "$ADAPTER_REF" "$ADAPTER_DIR"
fetch_repo "$APP_REPO" "$APP_REF" "$APP_DIR"

MAVEN_BIN="${MAVEN_BIN:-$(command -v mvn || true)}"
if [ -z "$MAVEN_BIN" ]; then
  MAVEN_BIN="$(bash "$ADAPTER_DIR/spike/scripts/bootstrap-maven.sh")"
fi

echo "== building the adapter"
"$MAVEN_BIN" -B -ntp -q -f "$ADAPTER_DIR/pom.xml" package -DskipTests
"$MAVEN_BIN" -B -ntp -q -f "$ADAPTER_DIR/pom.xml" dependency:copy-dependencies \
    -DoutputDirectory="$ADAPTER_DIR/target/libs" -DincludeScope=runtime

echo "== building the Lightwell application"
"$MAVEN_BIN" -B -ntp -q -f "$APP_MODULE/pom.xml" package -DskipTests
"$MAVEN_BIN" -B -ntp -q -f "$APP_MODULE/pom.xml" dependency:build-classpath \
    -Dmdep.outputFile="$OUT/app-classpath.txt" -DincludeScope=runtime

echo "== rendering the analysis context"
CLASSPATH_ARRAY=$(python3 -c '
import json, sys
print(json.dumps(open(sys.argv[1]).read().strip().split(":")))' "$OUT/app-classpath.txt")
sed -e "s|@APP_ROOT@|$(dirname "$APP_MODULE")|g" \
    -e "s|@SOURCE_ROOT@|$APP_MODULE/src/main/java|g" \
    -e "s|@APPLICATION_CLASSES@|$APP_MODULE/target/classes|g" \
    -e "s|@CLASSPATH_ARRAY@|$CLASSPATH_ARRAY|g" \
    context.template.json > "$OUT/context.json"

echo "== running the adapter (this is the analysis)"
"$JAVA_BIN" -Xmx6g \
    -cp "$ADAPTER_DIR/target/classes:$ADAPTER_DIR/target/libs/*" \
    com.projectlightpath.analysis.java.ManualAnalysisMain \
    --context="$OUT/context.json" \
    --output="$OUT/facts.json" \
    --attestation="$DEMO/attestation-manifest.json" \
    --attestation-output="$OUT/reachability.json"

echo
echo "== the reachability answer =="
python3 - "$OUT/reachability.json" "$OUT/facts.json" <<'PYEOF'
import json, sys
from collections import Counter
data = json.load(open(sys.argv[1]))
facts = json.load(open(sys.argv[2]))
fw = facts["frameworkFacts"]
kinds = Counter(f["relationshipType"] for f in fw)
print("framework facts (the container's runtime wiring):")
for kind in ("dependency_injection", "delegated_implementation",
             "generated_implementation", "proxy_dispatch",
             "framework_entrypoint", "lifecycle_callback"):
    if kinds.get(kind):
        print("  %-26s %d" % (kind, kinds[kind]))
sample = next((f for f in fw if f["relationshipType"] == "dependency_injection"), None)
if sample:
    print("  e.g. wiring: %s" % sample["caller"].split("(")[0].replace("spring:injection:", ""))
print()
for r in data["results"]:
    att = r["attestation"]
    print("SYMBOL:", att["displayName"], "->", r["mappingStatus"])
    # The adapter's native per-entrypoint selection (#100/PR #101):
    # one shortest chain per (symbol, entrypoint) pair, computed in the
    # analysis output itself. The full chain set stays in the JSON.
    byroot = {c["root"]["caller"]: c for c in r.get("entrypoints", [])}
    print("  %d entrypoints reach this symbol (%d total chains in the full output):"
          % (len(byroot), len(r["chains"])))
    for root, c in sorted(byroot.items()):
        possible = sum(1 for e in c["edges"] if e["certainty"] != "definite")
        print("  %s  --reaches-->  the affected symbol  (%d hop(s), %d possible)"
              % (root, len(c["edges"]), possible))
        for e in reversed(c["edges"]):
            print("      -> %-26s (%s)  %s" % (
                e["relationshipType"], e["certainty"], e["caller"].split(".")[-1]))
        if c["edges"]:
            print("      = the attested symbol: %s"
                  % c["edges"][0]["callee"].split(".")[-1])
    print("  unterminated branches: %d" % len(r["unterminated"]))
    print()
PYEOF
echo "Certainty legend:"
echo "  definite   — proven: compiler semantics or a framework guarantee."
echo "  possible   — real but unproven from source alone (e.g. which implementation"
echo "               the container injects for an interface call). Not a probability:"
echo "               it marks the hops that need runtime verification."
echo "  unresolved — abstained: never shown as a chain; reported as unterminated."
echo ""
echo "  Reading the impact answer: every entrypoint listed above REACHES the"
echo "  affected symbol — the walk only reports paths that exist. The certainty"
echo "  grades say how much verification each path needs:"
echo "    0 possible hops  -> impacted as-written; act on it."
echo "    N possible hops  -> impacted via a path whose runtime wiring needs"
echo "                        N checks (e.g. confirm no repositoryBaseClass"
echo "                        override) before acting on it."

echo "Full artifacts:"
echo "  fact sets:     $OUT/facts.json"
echo "  reachability:  $OUT/reachability.json"
