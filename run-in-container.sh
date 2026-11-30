#!/usr/bin/env bash
# In-container entrypoint: render the analysis context, run the adapter,
# print the attestation-driven reachability answer.
set -euo pipefail
cd /work

echo "== rendering the analysis context =="
python3 - <<'EOF' > /out/context.json
import json
cp = open('/work/app-classpath.txt').read().strip().split(':')
template = open('/work/context.template.json').read()
template = template.replace('@APP_ROOT@', '/work/app')
template = template.replace('@SOURCE_ROOT@', '/work/app/application/src/main/java')
template = template.replace('@APPLICATION_CLASSES@', '/work/app/application/target/classes')
template = template.replace('@CLASSPATH_ARRAY@', json.dumps(cp))
print(template)
EOF

echo "== running the adapter (this is the analysis) =="
java -Xmx6g \
    -cp "adapter-classes:libs/*" \
    com.projectlightpath.analysis.java.ManualAnalysisMain \
    --context=/out/context.json \
    --output=/out/facts.json \
    --attestation=/work/attestation-manifest.json \
    --attestation-output=/out/reachability.json

echo
echo "== the reachability answer =="
python3 - /out/reachability.json /out/facts.json <<'PYEOF'
import json, sys
from collections import Counter
data = json.load(open(sys.argv[1]))
facts = json.load(open(sys.argv[2]))
fw = facts["frameworkFacts"]
kinds = Counter(f["relationshipType"] for f in fw)
print("framework facts (the IoC layer a code graph cannot see):")
for kind in ("dependency_injection", "delegated_implementation",
             "generated_implementation", "proxy_dispatch",
             "framework_entrypoint", "lifecycle_callback"):
    if kinds.get(kind):
        print("  %-26s %d" % (kind, kinds[kind]))
print()
for r in data["results"]:
    att = r["attestation"]
    print("SYMBOL:", att["displayName"], "->", r["mappingStatus"])
    shown = 0
    for c in r["chains"]:
        if shown >= 4:
            print("  ... and %d more chains" % (len(r["chains"]) - shown))
            break
        shown += 1
        print("  chain (all edges definite: %s):" % c["allEdgesDefinite"])
        for e in c["edges"]:
            print("    %-24s %-9s %s" % (
                e["relationshipType"], e["certainty"],
                " <- ".join(p.split(".")[-1] for p in (e["caller"], e["callee"]))))
        print("    ROOT: %s (%s)" % (c["root"]["caller"], c["root"]["certainty"]))
    print("  total chains: %d | unterminated branches: %d" % (
        len(r["chains"]), len(r["unterminated"])))
    print()
PYEOF
