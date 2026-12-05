#!/usr/bin/env bash
# «Храповик» для замечаний анализатора кода — чтобы долг не копился.
#
#  • ошибки (error) и предупреждения (warning) — сборка падает сразу;
#  • мелкие замечания (info) — не больше числа в tool/analyze_baseline.txt.
#    Не считается только «package:flutter/material.dart is deprecated»: его даёт каждый экран,
#    пока не сделан переход на пакет material_ui — это число просто показывается в отчёте.
#    Стало больше — сборка падает и показывает новые замечания.
#    Стало меньше — сборка подсказывает уменьшить число в analyze_baseline.txt (оно только снижается).
#
# Отчёт пишется в analyze.txt (в журнал сборки и в сводку запуска), на сайт он больше не попадает.
set -uo pipefail

BASELINE_FILE="tool/analyze_baseline.txt"
baseline=$(grep -Eo '^[0-9]+' "$BASELINE_FILE" | head -1)

flutter analyze --no-fatal-infos --no-fatal-warnings > analyze.txt 2>&1
errors=$(grep -cE '^ *error •' analyze.txt || true)
warnings=$(grep -cE '^ *warning •' analyze.txt || true)
MATERIAL="'package:flutter/material.dart' is deprecated"
material=$(grep -c "$MATERIAL" analyze.txt || true)
infos=$(grep -E '^ *info •' analyze.txt | grep -vc "$MATERIAL" || true)

{
  echo "### Code check"
  echo "errors: $errors · warnings: $warnings · infos: $infos (allowed: $baseline) · material.dart imports: $material"
  echo
  echo '```'
  grep -E '^ *(error|warning|info) •' analyze.txt | grep -v "'package:flutter/material.dart' is deprecated" | head -60
  echo "+ $material × material.dart import deprecation (planned migration to material_ui, not counted)"
  echo '```'
} >> "${GITHUB_STEP_SUMMARY:-/dev/stdout}"

grep -E '^ *(error|warning) •' analyze.txt | head -40 | sed -E 's/^ *(error|warning) • (.*) • (.*):([0-9]+):([0-9]+) • (.*)$/::\1 file=\3,line=\4,col=\5::\2 (\6)/'

fail=0
if [ "$errors" -gt 0 ] || [ "$warnings" -gt 0 ]; then
  echo "::error::Code check: $errors error(s), $warnings warning(s) — fix them before merging"
  fail=1
fi
if [ "$infos" -gt "$baseline" ]; then
  echo "::error::Code check: $infos infos, allowed $baseline — new code added $((infos - baseline)) new issue(s):"
  grep -E '^ *info •' analyze.txt | grep -v "$MATERIAL" | head -20 | sed -E 's/^ *info • (.*) • (.*):([0-9]+):([0-9]+) • (.*)$/::warning file=\2,line=\3,col=\4::\1 (\5)/'
  fail=1
elif [ "$infos" -lt "$baseline" ]; then
  echo "::notice::Code check: $infos infos (allowed $baseline) — nice! Lower the number in $BASELINE_FILE to $infos"
fi
[ "$fail" -eq 0 ] && echo "Code check OK: $errors errors, $warnings warnings, $infos infos (allowed $baseline); material.dart imports: $material (not counted)"
exit $fail
