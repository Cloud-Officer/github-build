#!/usr/bin/env bash

# Refresh pinned versions in config/languages.yaml and config/options/*.yaml; run from the repo root.

set -euo pipefail

LANGUAGE_FILE="config/languages.yaml"

function require_version()
{
  local name="$1" value="$2" min_major="${3:-}"

  if [ -z "${value}" ] || [ "${value}" == "null" ]; then
    echo "::error::could not resolve the latest ${name} version" >&2
    exit 1
  fi

  if [[ "${min_major}" =~ ^[0-9]+$ ]] && { ! [[ "${value%%.*}" =~ ^[0-9]+$ ]] || [ "${value%%.*}" -lt "${min_major}" ]; }; then
    echo "::error::resolved ${name} ${value} is below the committed major version ${min_major}" >&2
    exit 1
  fi
}

# Newest patch of the last 4 minors of the last 4 majors, read by --no_strict_version_check to bump a pinned version file within its minor.
function latest_patches()
{
  jq -R -s -c '
    split("\n")
    | map(select(test("^[0-9]+\\.[0-9]+\\.[0-9]+$")) | split(".") | map(tonumber))
    | group_by(.[0:2]) | map(max)
    | group_by(.[0]) | .[-4:] | map(.[-4:]) | flatten(1)
    | map(map(tostring) | join("."))'
}

function write_patches()
{
  local name="$1" language="$2" patches="$3"

  if [ -z "${patches}" ] || [ "${patches}" == "[]" ]; then
    echo "::error::could not resolve the ${name} patch versions" >&2
    exit 1
  fi

  PATCHES="${patches}" yq e --indent=2 ".${language}.latest_patches = (env(PATCHES) | ... style=\"\")" -i "${LANGUAGE_FILE}"
}

# Go

latest=$(curl -fsS "https://go.dev/VERSION?m=text" || true)
latest_go=$(echo "${latest#go}" | awk 'NR==1 { print $1 }')
require_version "Go" "${latest_go}"
export latest_go
yq e --indent=2 '(.go.setup_options[] | select(.name == "go-version").value) = env(latest_go)' -i "${LANGUAGE_FILE}"
yq e --indent=2 '(.proto.setup_options[] | select(.name == "go-version").value) = env(latest_go)' -i "${LANGUAGE_FILE}"
go_patches=$(curl -fsS "https://go.dev/dl/?mode=json&include=all" | jq -r '.[].version | ltrimstr("go")' | latest_patches || true)
write_patches "Go" "go" "${go_patches}"

# Node.js (track the latest LTS release, not the newest Current release)

node_index=$(curl -fsS "https://nodejs.org/dist/index.json" || true)
latest=$(echo "${node_index}" | jq -r '[.[] | select(.lts)][0].version' || true)
latest_node=${latest#v}
require_version "Node.js" "${latest_node}"
export latest_node
yq e --indent=2 '(.js.setup_options[] | select(.name == "node-version").value) = env(latest_node)' -i "${LANGUAGE_FILE}"
node_patches=$(echo "${node_index}" | jq -r '.[].version | ltrimstr("v")' | latest_patches || true)
write_patches "Node.js" "js" "${node_patches}"

# Java (track the latest LTS major, not a hardcoded interim release or exact patch)

latest_java=$(curl -fsS "https://api.adoptium.net/v3/info/available_releases" | jq -r '.most_recent_lts' || true)
require_version "Java" "${latest_java}"
export latest_java
yq e --indent=2 '(.kotlin.setup_options[] | select(.name == "java-version").value) = env(latest_java)' -i "${LANGUAGE_FILE}"

# PHP

releases=$(curl -fsS "https://www.php.net/releases/index.php?json=1" || true)
latest_php=$(echo "${releases}" | jq -r 'to_entries | map(.value) | map(select(.version | test("^8\\."))) | map(.version)[]' | sort -V | tail -n1 || true)
require_version "PHP" "${latest_php}"
export latest_php
yq e --indent=2 '(.php.setup_options[] | select(.name == "php-version").value) = env(latest_php)' -i "${LANGUAGE_FILE}"
php_patches=$(curl -fsS "https://www.php.net/releases/index.php?json&version=8&max=1000" | jq -r 'keys[]' | latest_patches || true)
write_patches "PHP" "php" "${php_patches}"

# Xcode

releases=$(curl -fsS "https://xcodereleases.com/data.json" || true)
latest_xcode=$(echo "${releases}" | jq -r '[.[] | select(.version.release.release == true) | .version][0].number' || true)
require_version "Xcode" "${latest_xcode}"
export latest_xcode
yq e --indent=2 '(.proto.setup_options[] | select(.name == "xcode-version").value) = env(latest_xcode)' -i "${LANGUAGE_FILE}"

# Python

python_versions=$(mise ls-remote python || true)
latest_python=$(echo "${python_versions}" | grep -E '^[0-9]+\.[0-9]+\.[0-9]+$' | sort -V | tail -n1 || true)
require_version "Python" "${latest_python}"
export latest_python
yq e --indent=2 '(.python.setup_options[] | select(.name == "python-version").value) = env(latest_python)' -i "${LANGUAGE_FILE}"
write_patches "Python" "python" "$(echo "${python_versions}" | latest_patches || true)"

# Ruby

ruby_versions=$(mise ls-remote ruby || true)
latest_ruby=$(echo "${ruby_versions}" | grep -E '^[0-9]+\.[0-9]+\.[0-9]+$' | sort -V | tail -n1 || true)
require_version "Ruby" "${latest_ruby}"
export latest_ruby
yq e --indent=2 '(.ruby.setup_options[] | select(.name == "ruby-version").value) = env(latest_ruby)' -i "${LANGUAGE_FILE}"
write_patches "Ruby" "ruby" "$(echo "${ruby_versions}" | latest_patches || true)"

# MongoDB (upstream tags only: DocumentDB engine versions are not MongoDB server releases or mongo image tags)

current_mongodb=$(yq e '(.options[] | select(.name == "mongodb-version").value)' "config/options/mongodb.yaml" || true)
latest_mongodb=$(curl -fsS 'https://api.github.com/repos/mongodb/mongo/tags?per_page=100' | jq -r '[.[].name | select(test("^r[0-9]+\\.[0-9]+\\.[0-9]+$")) | ltrimstr("r")] | sort_by(split(".") | map(tonumber)) | last' || true)
require_version "MongoDB" "${latest_mongodb}" "${current_mongodb%%.*}"
export latest_mongodb
yq e --indent=2 '(.options[] | select(.name == "mongodb-version").value) = env(latest_mongodb)' -i "config/options/mongodb.yaml"

# MySQL (Aurora)

latest_mysql=$(aws rds describe-db-engine-versions --engine aurora-mysql --query 'DBEngineVersions[*].EngineVersion' --output text 2>/dev/null | tr '\t' '\n' | sort -V | tail -n1 | sed -E 's/^([0-9]+\.[0-9]+).*/\1/' || true)

if [ -z "${latest_mysql}" ]; then
    latest_mysql=$(curl -fsS https://dev.mysql.com/downloads/mysql/ | grep -oE 'MySQL Community Server [0-9]+\.[0-9]+\.[0-9]+' | head -n1 | grep -oE '[0-9]+\.[0-9]+' | head -n1 || true)
fi

require_version "MySQL" "${latest_mysql}"
export latest_mysql
yq e --indent=2 '(.options[] | select(.name == "mysql-version").value) = env(latest_mysql)' -i "config/options/mysql.yaml"

# Valkey (ElastiCache)

latest_valkey=$(aws elasticache describe-cache-engine-versions --engine valkey --query 'CacheEngineVersions[*].EngineVersion' --output text 2>/dev/null | tr '\t' '\n' | sort -V | tail -n1 || true)

if [ -z "${latest_valkey}" ]; then
    latest_valkey=$(curl -fsS https://api.github.com/repos/valkey-io/valkey/releases | jq -r '[.[] | select(.tag_name | test("^[0-9]+\\.[0-9]+\\.[0-9]+$")) | .tag_name] | first' || true)
fi

# actions-setup-redis supports only the valkey minors it lists; anything else falls back to "latest".
valkey_versions=$(curl -fsS https://raw.githubusercontent.com/shogo82148/actions-setup-redis/main/src/versions/valkey.json | jq -r '[.[].version | split(".")[0:2] | join(".")] | unique | .[]' || true)
valkey_minor=$(echo "${latest_valkey}" | grep -oE '^[0-9]+\.[0-9]+' || true)

if [ -z "${latest_valkey}" ] || [ -z "${valkey_minor}" ] || ! grep -q "^${valkey_minor}$" <<< "${valkey_versions}"; then
    latest_valkey="latest"
fi

export latest_valkey
yq e --indent=2 '(.options[] | select(.name == "redis-version").value) = env(latest_valkey)' -i "config/options/redis.yaml"

# OpenSearch: list-versions caps Elasticsearch at 7.10, so track the OpenSearch_* line as major.minor.

latest_opensearch=$(aws opensearch list-versions --query 'Versions[*]' --output text 2>/dev/null | tr '\t' '\n' | grep -E '^OpenSearch_[0-9]+\.[0-9]+$' | sed 's/OpenSearch_//' | sort -V | tail -n1 || true)

if [ -z "${latest_opensearch}" ]; then
    latest_opensearch=$(curl -fsS https://api.github.com/repos/opensearch-project/OpenSearch/releases | jq -r '[.[] | select(.tag_name | test("^[0-9]+\\.[0-9]+\\.[0-9]+$")) | .tag_name | split(".")[0:2] | join(".")] | first' || true)
fi

require_version "OpenSearch" "${latest_opensearch}"
export latest_opensearch
yq e --indent=2 '(.options[] | select(.name == "opensearch-version").value) = env(latest_opensearch)' -i "config/options/opensearch.yaml"
