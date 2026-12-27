## Summary

- Why this change exists
- What the device or repo does differently

## Test plan

- [ ] `bash scripts/test/run.sh` succeeds
- [ ] `bash scripts/compile.sh` succeeds
- [ ] New optional device behaviour has an `INKADS_FEATURE_*` flag, is listed
      in `targets.json`, and is enabled on every `full` target
- [ ]

## Feedback focus

- What the human should look at on the device, in Serial, or in the diff

<!-- Fill every field: keep one value per field and replace each <…>. Keep the marker line. -->
<!-- session-attribution:v1 -->
### Session Attribution
- **session_id:** `<CLAUDE_CODE_SESSION_ID | cursor-bc-id | manual>`
- **agent_tool:** `claude-cloud` | `cursor` | `grok-bot`
- **model_tier:** `claude-frontier` | `flash-haiku`
- **project:** `Tenancy` | `Flags` | `LeaseMate` | `Custom Fields` | `InkAds` | `Platform`
- **area_lock:** `area:<name>`
- **closed_issues:** `#A (<ptsA>pt), #B (<ptsB>pt)`
- **total_points:** `<sum>`
- **merge_conflicts_resolved:** `<0 | integer count of conflict/rebase resolutions>`
- **conflict_turns_est:** `<0 | integer agent turns spent resolving conflicts>`
- **rework_label:** `none` | `rework:decision-change` | `rework:spec-gap` | `rework:ai-defect`
