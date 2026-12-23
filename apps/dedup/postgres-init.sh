#!/bin/sh
# Runs once, on an empty volume. Two databases with an owner each: the registry must
# not read the platform's tables, nor the platform the registry's.
set -eu

psql -v ON_ERROR_STOP=1 -U postgres -d postgres \
  -v platform_password="$PLATFORM_DB_PASSWORD" \
  -v registry_password="$REGISTRY_DB_PASSWORD" <<'SQL'
CREATE ROLE platform LOGIN PASSWORD :'platform_password';
CREATE ROLE registry LOGIN PASSWORD :'registry_password';
CREATE DATABASE dedupe OWNER platform;
CREATE DATABASE registry OWNER registry;
REVOKE CONNECT ON DATABASE dedupe, registry, postgres FROM PUBLIC;
SQL
