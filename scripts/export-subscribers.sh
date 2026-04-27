#!/bin/bash
# export-subscribers.sh — dumps oai_db to database/oai_db_with_subscribers.sql
# Run after modifying subscribers, then git add + commit + push.
set -euo pipefail
REPO_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
OUT="$REPO_DIR/database/oai_db_with_subscribers.sql"
mkdir -p "$REPO_DIR/database"
echo "Exporting oai_db..."
docker exec mysql mysqldump -u root -plinux \
    --no-tablespaces --skip-comments \
    --add-drop-database --databases oai_db > "$OUT"
COUNT=$(docker exec mysql mysql -u root -plinux -D oai_db -sNe \
    "SELECT COUNT(*) FROM AuthenticationSubscription;" 2>/dev/null || echo "?")
echo "Done: $COUNT subscriber(s) -> $OUT"
echo ""
echo "Next steps:"
echo "  git add database/oai_db_with_subscribers.sql"
echo "  git commit -m 'chore: update subscriber database'"
echo "  git push"
