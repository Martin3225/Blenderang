# AGENTS.md

## Workflow

- Commit finished, test-verified work yourself without asking: one logical change per
  commit, imperative English subject. Pushing still needs the user's go-ahead.
- The only remote is `github`.

## Release

1. Bump the version in both `addons/blenderang/plugin.cfg` and
   `tools/blenderang/blender_manifest.toml` (they must match).
2. `python tests/run_tests.py --release` must pass (a skip fails it); CI doesn't run
   tests (needs Godot + Blender).
3. Commit, then `git tag vX.Y.Z` and push branch + tag to `github` (triggers
   `.github/workflows/release.yml`).
4. The workflow builds `blenderang-godot-X.Y.Z.zip` and `blenderang-blender-X.Y.Z.zip`
   (`tools/build_release.py`) and attaches them to the GitHub release; it fails on a
   tag/version mismatch. v0.1.0 predates this: its Blender zip is `blenderang-0.1.0.zip`.
5. Godot Asset Library is not automated: it serves the repo archive (trimmed by
   `.gitattributes` export-ignore); point the listing at the new tag by hand.

## Invariants

- Source `.blend` resolution is implemented twice and must stay identical:
  `addons/blenderang/bb_paths.gd` (Godot) and `tools/blenderang/bridge.py` (Blender).
  Change both and add tests on both sides (`tests/godot/tests/unit/test_paths.gd`,
  `tests/blender/test_build.py`).
- The scene key (`<stem>-<md5(res:// scene path)[:8]>`) names every per-scene file in
  `.pipeline/` and is also implemented twice: `BBManifest.scene_key` and `bridge.scene_key`.
  Test vectors live on both sides; never key by file name alone.
- `.pipeline/local/` (`sources.json`, `settings.json`) is personal, gitignored, and read by
  both sides. Shared files (manifests, `.bbsrc`) never contain personal absolute paths.
- Import from Blender is validate → three-way plan by `bb_id` against the baseline
  (`<key>.last.json`) → one undo action. A Godot-only edit is never reverted, a malformed
  manifest changes nothing, and removing a node never discards Godot-authored descendants.
- Manifests and reload requests are published atomically (temp file + rename).
- Terrain3D is optional: no parse-time references to its classes (`editor` suite smoke-tests
  a clean install).
- Code, comments, UI and docs are in English.
