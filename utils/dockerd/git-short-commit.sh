#!/bin/sh
#
#	USAGE: git-short-commit.sh <GIT_URL> <GIT_REF> <GIT_DIR>
#

set -e

error() {
	echo "ERROR: ${*}" >&2
	exit 1
}

GIT_URL="${1}"
if [ -z "${GIT_URL}" ]; then
	error "Git URL not specified"
fi

GIT_REF="${2}"
if [ -z "${GIT_REF}" ]; then
	error "Git reference not specified"
fi

GIT_DIR="${3}"
if [ -z "${GIT_DIR}" ]; then
	error "Git clone directory not specified"
fi

GIT_URL="${GIT_URL#https://}"
GIT_URL="${GIT_URL#http://}"
GIT_URL="${GIT_URL#git@}"
GIT_URL="${GIT_URL#github.com/}"

OWNER_REPO="${GIT_URL%.git}"
OWNER="${OWNER_REPO%%/*}"
REPO="${OWNER_REPO##*/}"

GITHUB_API_URL="https://api.github.com/repos/${OWNER}/${REPO}/commits/${GIT_REF}"

echo "Fetching commit from '${GITHUB_API_URL}'" >&2

COMMIT_HASH="$(curl -sSL "${GITHUB_API_URL}" | grep -o '"sha": *"[^"]*"' | head -1 | cut -d'"' -f4)"

if [ -z "${COMMIT_HASH}" ]; then
	error "Failed to fetch commit hash for ${GIT_REF}"
fi

printf '%s\n' "${COMMIT_HASH}" | cut -c1-7
