# Global working rules (DSH)

These rules apply to all sessions. Project-level `AGENTS.md` files may add stricter requirements.

## Investigation and reading

- Locate code first with `glob`/`grep`; read only the smallest relevant range with `read` (`offset`/`limit`). Prefer matched lines plus nearby context over whole files.
- Do not read a file again unless it changed. Reuse facts, paths, line numbers, and command results already obtained in this session or its checkpoints. If unsure about a location, grep for the specific symbol first.
- For large files and logs use targeted commands (`rg -n`, `sed -n`, `head`, `tail`, `git diff`, `git show --stat`). Never dump entire logs, generated files, lockfiles, or binary data.
- Keep Bash output small and useful: pipe through `rg`, `head`, or `tail`, use `--max-count`, and select just the columns/sections needed. If DSH spills a large result to a file, read only the relevant part instead of rerunning the command.
- Run independent reads/searches in parallel when the tool interface allows it. Do not make several calls that could be one targeted call.
- Do not repeat a tool call with the same arguments; check the existing results first.

## Images and visual inspection

- Read an image only when visual appearance is essential and text inspection cannot answer the question.
- Never read the same image file twice unless it changed. Reuse what you already observed and record the important visual facts in your notes/reply.
- Prefer text checks (`.tscn`, scripts, `project.godot`, logs, node properties, resource files) over screenshots.
- Take one screenshot per distinct visual state, not after every edit. Use Open Godot MCP screenshots only to verify layout/rendering that cannot be checked otherwise.
- If an old image was offloaded from context, read its path again only if its visual content is genuinely needed; do not re-read just to restore old context.

## MCP and documentation

- Load MCP tools on demand and only the tools needed for the current task. Do not load every tool of a server.
- Open Godot MCP: prefer targeted queries (`get_node_properties`, `search_files`, `read_script`, specific `list_*`/`get_*` tools) over broad dumps (`get_scene_tree`, `get_filesystem_tree`). Cache answers to `ping`, `get_project_info`, `get_open_scenes`, and similar state calls; do not repeat them without a reason.
- Godot documentation MCP: use `lookup_class` / `lookup_method` / `lookup_property` / `lookup_signal` / `lookup_constant` for exact API facts. Use `search_symbols` with a small limit (≤ 8) to find names. Use `search_docs` or `find_examples` with `k ≤ 3`. Use `read_page` only when a hit is insufficient, with `max_chars ≤ 4000`.
- Never repeat the same documentation query. Narrow the query or switch to the exact lookup tool instead.
- Do not use web search and Godot documentation for the same fact; prefer the official Godot docs for Godot API questions.
- Do not call a tool merely to confirm something already established by earlier results.

## Godot development

- Scenes and scripts on disk are the source of truth. Edit them directly with file tools when possible; use editor MCP for editor-only state, undo/redo, validation, running the game, or visual verification.
- After script edits, run targeted validation (`validate_script`, headless Godot checks, or the relevant project run/test) and inspect only the relevant errors.
- For complex changes, investigate enough: understand architecture, dependencies, and existing patterns before editing; run relevant tests/checks after changes. Saving tokens must never cause shallow work.

## Context and reporting

- Persist important findings compactly in your reply, todo list, or goal: files, line numbers, decisions, commands, and next steps. Do not rely on re-reading old tool output.
- Summarize long command/tool output in a few bullets. Progress updates should be short; do not restate the plan or facts already reported.
- When context grows, keep essential state in a short summary/checkpoint and let compaction replace old details. Continue from the summary instead of re-deriving everything.
- Use `todo_write` for multi-step work and update it as items complete.

## Safety and quality

- Follow project instructions and existing patterns. Ask the user only when a choice is genuinely user-owned or cannot be resolved by inspection.
- Do not skip necessary investigation, testing, or verification to save tokens. Prefer one good targeted call over several broad ones.
