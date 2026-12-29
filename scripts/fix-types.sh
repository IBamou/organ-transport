#!/usr/bin/env bash
set -e
cd "$(dirname "$0")"

for app in simulator-api monitor-api; do
  [ -d "apps/$app" ] || continue
  cat > "apps/$app/tsconfig.json" <<'EOF'
{
  "compilerOptions": {
    "target": "ES2022",
    "module": "ESNext",
    "moduleResolution": "Bundler",
    "types": ["node"],
    "strict": true,
    "noEmit": true,
    "skipLibCheck": true
  },
  "include": ["src"]
}
EOF
done

cat > apps/simulator-ui/tsconfig.json <<'EOF'
{
  "compilerOptions": {
    "target": "ES2022",
    "module": "ESNext",
    "moduleResolution": "Bundler",
    "lib": ["ES2022", "DOM"],
    "jsx": "react-jsx",
    "types": ["vite/client"],
    "strict": true,
    "noEmit": true,
    "skipLibCheck": true
  },
  "include": ["src"]
}
EOF

npm install -D @types/ws -w simulator-api

for dir in apps/*; do
  [ -f "$dir/tsconfig.json" ] || continue
  echo "Checking $dir"
  npx tsc -p "$dir" || true
done