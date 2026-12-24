#!/usr/bin/env bash
# Usage: test-learned-words.sh [resources]. Needs the installed model, like scripts/test-direct-input.sh without arguments.
exec "$(dirname "${BASH_SOURCE[0]}")/model-qa.sh" LearnedWordsQA "$@"
