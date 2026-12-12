#!/bin/sh
# Compiles the assistant's Foundation-only layer (wire formats, stream parsing,
# attachments and the file store, Markdown parsing) together with main.swift and runs it. No simulator needed.
#
#   Tools/AssistantTests/run.sh
set -eu

root="$(cd "$(dirname "$0")/../.." && pwd)"
build="$(mktemp -d)"
trap 'rm -rf "$build"' EXIT

swiftc -O -o "$build/assistant-tests" \
    "$root/Relay/Models/JSONValue.swift" \
    "$root/Relay/Models/LenientDecoding.swift" \
    "$root/Relay/Models/AssistantModels.swift" \
    "$root/Relay/Services/Assistant/LLMCore.swift" \
    "$root/Relay/Services/Assistant/AnthropicFormat.swift" \
    "$root/Relay/Services/Assistant/OpenAIChatFormat.swift" \
    "$root/Relay/Services/Assistant/OpenAIResponsesFormat.swift" \
    "$root/Relay/Services/Assistant/AssistantFileStore.swift" \
    "$root/Relay/Services/Assistant/AssistantConversationStore.swift" \
    "$root/Relay/Services/Assistant/AssistantBackground.swift" \
    "$root/RelayActivity/AssistantActivityAttributes.swift" \
    "$root/Relay/Helpers/MarkdownParser.swift" \
    "$root/Tools/AssistantTests/main.swift"

"$build/assistant-tests" "$@"
