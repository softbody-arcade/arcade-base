#!/usr/bin/env bash
set -eu
app=probes/playtest/client/ui/modules/apps/ArcadePlaytest/app.vue
grep -Eq "import \{ vBngTextInput \} from '@/common/directives'" "$app"
grep -Eq '<input[^>]*v-bng-text-input' "$app"
grep -Eq 'arcadePlaytest.answer\(.*\$\{status.value.index\}' "$app"
grep -Fq "(status.say == null || status.last !== 'NOTE ' + status.say)" "$app"
