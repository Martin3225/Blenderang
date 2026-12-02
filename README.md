<h1 align="center">Blenderang</h1>

<p align="center">
  <b>Throw your Godot scene into Blender. Catch it back.</b><br>
  Open your Godot scene in Blender with one click, move things around and reshape models,<br>
  then send it all straight back to Godot.
</p>

<p align="center">
  <img src="https://img.shields.io/badge/Godot-4.7-478cbf?logo=godotengine&logoColor=white" alt="Godot 4.7">
  <img src="https://img.shields.io/badge/Blender-5.2-e87d0d?logo=blender&logoColor=white" alt="Blender 5.2">
  <img src="https://img.shields.io/badge/license-MIT%20%2B%20GPL--3.0-green" alt="License">
</p>

---

## Why

Godot is great for building the game, and Blender is great for arranging and
shaping the world. Moving between them usually means exporting, importing and
fixing things by hand. Blenderang makes it a round trip that starts and ends
in Godot:

1. In Godot, click **Blender**. Your scene opens in Blender, fully built.
2. Move objects, reshape models, add new ones.
3. Click **Send to Godot**. The scene updates in the editor, ready to play.

It's made for **whiteboxing and modelling inside your real game levels**.
Instead of building a model in an empty Blender file and guessing how it will
fit, you shape it right where it stands, surrounded by the actual level from
Godot: terrain, buildings, characters and all.

What you get:

- **Lay out scenes in Blender.** Move, rotate, scale, duplicate and delete
  objects, then send the new layout back to the `.tscn`.
- **Edit models in context.** Open a model's source `.blend` with the rest of
  the level around it, edit it, press `Ctrl+S`, and the `.glb` is re-exported
  and reimported by Godot.
- **No source `.blend`? No problem.** *Make source* turns any `.glb` into an
  editable `.blend` next to the asset.
- **The `.tscn` stays the truth.** Blender never saves its own copy of the
  scene, so nothing can drift out of sync and `git pull` never breaks it.
- **One undo.** Each import from Blender is a single undo step in Godot.
- **Terrain3D preview.** Your [Terrain3D](https://github.com/TokisanGames/Terrain3D)
  terrain shows up in Blender with a baked colour map, so you can place things
  on it. It's read-only: you can't sculpt or paint the terrain in Blender.
- **Safe for teams.** People who don't use Blender don't need to do anything.
  The game still uses only `.glb` / `.fbx`.

## Requirements

| | version |
|---|---|
| Godot | 4.7 (tested) |
| Blender | 5.2 (tested) |
| OS | Windows and Linux. macOS is untested. |

## Installation

Blenderang has two parts: a **Godot editor plugin** and a **Blender
extension**. You need both.

### 1. Godot plugin

**From the Asset Library (easiest):** in Godot open the **AssetLib** tab,
search for *Blenderang*, click **Download**, then **Install**.

**Manually:** download `blenderang-godot-x.y.z.zip` from the
[latest release](https://github.com/Martin3225/Blenderang/releases/latest) and
unzip it into your project's root folder (it contains `addons/blenderang/`).

Then:

1. Enable it in `Project ▸ Project Settings ▸ Plugins`.
2. Set the path to Blender in
   `Editor Settings ▸ FileSystem ▸ Import ▸ Blender ▸ Blender Path`.
   This is the same setting Godot uses for importing `.blend` files, so you
   may already have it.

| Blender installed from | typical path |
|---|---|
| Windows installer | `C:\Program Files\Blender Foundation\Blender 5.2\blender.exe` |
| Windows, Steam | `C:\Program Files (x86)\Steam\steamapps\common\Blender\blender.exe` |
| Linux package / AUR | `/usr/bin/blender` |
| Linux, Steam | `~/.local/share/Steam/steamapps/common/Blender/blender` |
| Linux, Flatpak | `/var/lib/flatpak/exports/bin/org.blender.Blender` |

> **Keep Godot's own `.blend` import off.** Blenderang works with `.glb` /
> `.fbx`. If `filesystem/import/blender/enabled` is on, projects will show
> errors on machines without Blender.

### 2. Blender extension

1. Download `blenderang-blender-x.y.z.zip` from the
   [latest release](https://github.com/Martin3225/Blenderang/releases/latest).
2. In Blender: `Edit ▸ Preferences ▸ Get Extensions ▸ ⌄ ▸ Install from Disk…`
   and pick the zip. Don't unzip it.
3. Make sure **Blenderang** is enabled under `Add-ons`.

<details>
<summary>For developers: link the extension from a git clone</summary>

So that `git pull` updates it.

**Windows** (Command Prompt as administrator):

```bat
mklink /J "%APPDATA%\Blender Foundation\Blender\5.2\extensions\user_default\blenderang" "C:\path\to\Blenderang\tools\blenderang"
```

**Linux:**

```sh
ln -sfn "$PWD/tools/blenderang" ~/.config/blender/5.2/extensions/user_default/blenderang
# Flatpak
ln -sfn "$PWD/tools/blenderang" ~/.var/app/org.blender.Blender/config/blender/5.2/extensions/user_default/blenderang
```

Then in Blender: `Edit ▸ Preferences ▸ Add-ons ▸ ⌄ ▸ Refresh Local` and
enable **Blenderang**.

To build both release zips yourself: `python tools/build_release.py`
(writes them to `dist/`).

</details>

## Quick start

A five-minute tour: move a prop, then edit its model.

### Move things around

1. Open a 3D scene in Godot that contains some `.glb` or `.fbx` models.
2. Click the **Blender** button in the 3D editor toolbar (next to
   *Transform* and *View*).
   You can also right-click the scene tab, or a `.tscn` in the FileSystem
   dock, and choose **Open in Blender**.
3. Blender opens and builds the scene by itself. While Blender starts, a panel
   in the middle of the Godot editor shows it; while the scene builds, Blender
   shows how far it got (*Loading the level*, *Placing models 12/40*) instead of
   its splash screen. A second click meanwhile doesn't start another Blender.
   Then press `N` in Blender and open the **Blenderang** tab.
4. Move, rotate or duplicate (`Shift+D`) a few models.
5. Click **Send to Godot**.
6. Switch back to Godot. The scene updates within a second. Don't like it?
   `Ctrl+Z` undoes the whole import.

### Edit a model

1. In the Blenderang panel, find the model in the **Models and parts** list
   (the search box matches the name, the node path and the asset file). Models
   inside an instanced scene or a physics body are listed there too, as parts
   of their unit (see [What Blender may change](#what-blender-may-change)).
2. If it says **Pick source**, the model has no `.blend` yet. Pick an existing
   one, or select the model, press `Tab` and choose **Make source**: this
   creates `model.blend` next to `model.glb` (or in the models folder, see
   below), ready for editing.
3. Click **Edit** (or `Tab` ▸ **Edit model**). The model's `.blend` opens with
   the rest of the level around it as locked context, so you can see how it fits.
   The view stays where it was: you look at the model from the same spot as in the scene.
4. Change the model, then press `Ctrl+S`. The `.blend` is saved and the `.glb`
   is re-exported. Godot reimports it on its own.
5. Click **Save and return to scene** to go back to the layout.

That's it.

To edit a model without a scene, right-click its `.glb` / `.fbx` in Godot's
FileSystem dock and choose **Open source in Blender**. `Ctrl+S` there
re-exports the asset into your project the same way. A model Godot finds no
source for offers only **Pick source .blend…** there; the file dialog starts at
the asset's mirrored path in the models folder.

A source stays linked to its asset after **Save and return to scene**: the
link is stored in the `.blend` itself. Reopening it by hand with Blenderang
enabled still re-exports on `Ctrl+S`, without restoring the old scene context.
The **Auto save to Godot** switch in the panel turns the export on save off and
on again for the whole file; it's saved in the `.blend`, so it's the same for
everyone. **Export now** exports without saving.

### Export a new model

A `.blend` you made yourself, not from Godot, can export into the game too:

1. Save it in the models folder (or in the Godot project).
2. In the Blenderang panel, click **Link to Godot** (export with **Export now**)
   or **Auto save to Godot** (`Ctrl+S` exports too). It offers the Godot
   project, the models folder and the `.glb`, all editable and with a file
   browser: the project folder + `assets/` + the file's path in the models
   folder (`<models folder>/props/lamp.blend` → `res://assets/props/lamp.glb`;
   next to the `.blend` when it lies in the project itself). Outside the
   models folder the path is only a guess from the file's name, and the
   dialog says so. The models folder you set here is saved for the Godot
   project, only for you, and Godot uses it too.
3. The active collection gets a glTF exporter (with *Apply modifiers* on). If
   the Scene Collection is active, a collection named after the file is
   created and the scene's objects move into it.

The panel shows what the export means in Godot: whether the `.glb` already
exists (and gets overwritten) and whether Godot finds this `.blend` as its
source, so **Edit** in Godot opens it. Godot finds a source by name, so when it
doesn't find this `.blend` (another name, Save As, several models in one file),
the export writes `<asset>.bbsrc` pointing at it. That works for a `.blend` in
the project or the models folder; one elsewhere gets a warning. An asset whose
source is another `.blend` keeps it, with a warning that the export overwrites it.

Blender knows a Godot project once it has opened it from Godot; you can also
add or remove projects in `Preferences ▸ Add-ons ▸ Blenderang`. The `assets`
folder is a project setting, `Project Settings ▸ Blenderang ▸ Models ▸ Project
Folder`; leave it empty if the models folder mirrors the whole project.

### Animate a cutscene (prototype)

Animate in Blender, wire up events in Godot. Motion goes one way, from
Blender into a Godot `Animation` resource; Godot keeps everything else
(sounds, method calls, particles, AI, physics).

1. Open the level in Blender from Godot and click **New cutscene…** in the
   panel. It creates `cutscenes/<name>.blend` (in the models folder when one is
   set) that exports to `res://cutscenes/<name>.glb`, and opens it.
2. The level is there as locked context, rebuilt every time the file opens
   and never saved into it. **Reload level from Godot** brings it up to date
   after the level changed in Godot (**Load level from Godot** when this
   computer has no manifest of the level yet). Godot has to be running.
3. Select what should move and click **Animate**: a model, a unit, a part, or
   a locked Godot node (camera, character, body; plain organizing `Node3D`s
   aren't in the level and can't be picked). An object bound to that Godot
   node appears in the cutscene, and the level's geometry follows it. A Godot
   `Camera3D` becomes a Blender camera with the same field of view. **Bind to
   Godot node…** binds an object you made yourself (a camera on a dolly).
4. Animate as usual: keys, curves, constraints, NLA. `Ctrl+S` saves and
   exports the `.glb`; the cutscene collection must be included in the view
   layer, otherwise the export is refused (it would lose the scene's timing).
5. Godot reimports it and writes the motion into `res://cutscenes/<name>.tres`,
   an `Animation` you add to an `AnimationPlayer` in the level; track paths
   follow that player's root node, so add it before the next export. Add your
   own tracks to it in Godot: method calls, audio, particles.

Every export replaces only the tracks Blenderang wrote (Godot marks them as
*imported*). Tracks you added in Godot are never touched, so the Godot work
doesn't have to be redone. If you animate a property the cutscene also moves
(in any track type: transform, value or Bézier), yours wins and Godot warns
about it. The motion is sampled once per frame, so tweak it in Blender, not in
Godot. Blenderang only writes into a `.tres` it created for that `.glb`
(`bb_cutscene_source` metadata); an unrelated `Animation` with the same name
is left untouched and both sides refuse to use it.
`Project ▸ Tools ▸ Blenderang ▸ Update cutscene animations` rewrites all of
them by hand.

Not yet: bones of characters in the level, and properties other than the
camera's field of view.

### What is shared and what is yours

Only where the repositories are on your disk is personal; everything else is
shared through the files:

| what | where | shared |
|---|---|---|
| Godot projects on this disk | Blender config, `blenderang_projects.json` | no |
| models folder on this disk | `.pipeline/local/settings.json` in the Godot project | no |
| sources outside both repositories | `.pipeline/local/sources.json` | no |
| the asset a model exports to (`res://…`) and its Godot uid, the Godot project's name, Auto save | the `.blend`, on the model's collection | yes |
| the exporter's path | the `.blend`, relative to it (`//…`) | yes |
| a source picked by hand | `<asset>.bbsrc` | yes |

A `.blend` finds its Godot project by where it lies (in the project or its
models folder), otherwise by the project's name. While you edit a model from a
scene, Blender keeps the scene to return to in `blenderang_edit.json`; the
entry is removed when you return.

### Moving and renaming files

- **A `.glb` in Godot's FileSystem dock** (a single file or a whole folder):
  its source follows. Its `.bbsrc` and personal pick move with it, and when
  Godot wouldn't find the source at the new path (renamed asset, a `.blend`
  left next to the old place), a `.bbsrc` there points to it. The `.blend`
  learns about it when it opens, saves or exports: it keeps Godot's uid of the
  asset (from its `.import`) and finds the asset under its new path, instead of
  recreating it at the old one. The uid is recorded once Godot has imported the
  asset and the `.blend` was opened or saved after that.
- **A `.blend`** (file manager, `git mv`, Save As): it keeps exporting to the
  same asset. If Godot no longer finds it by name, the next export writes a
  `.bbsrc`. After Save As the old file remains Godot's source until you delete it.
  A personal source (outside the project and the models folder) has to be
  picked again.
- **A collection** in Blender: its name doesn't matter. Don't nest one model's
  collection inside another's: the outer `.glb` would contain both.

## How it works

### What Blender may change

Godot stays in charge of the scene: it adds and removes nodes, and owns the
gameplay and the physics. Blender edits the `.blend` sources of your models
where they stand, and moves things. Every time you open a scene in Blender,
Blenderang marks new nodes with a `bb_id` metadata entry. **Only nodes with
`bb_id` are ever changed by Blender**, and there are two kinds of them:

| kind | which nodes | in Blender |
|---|---|---|
| **model** | a `.glb` / `.fbx` instance placed in the scene itself, not under a physics body | move, rotate, scale, duplicate (`Shift+D`), delete |
| **unit** | an instanced scene (`House.tscn`) or a physics body (`StaticBody3D`) that contains models | move, rotate, scale as a whole, with its collisions and scripts; never added or removed |

The models inside a unit are its **parts**. They move only with their unit:
selecting a part selects its unit too, so `G`, `R`, `S` and the gizmo move the
whole unit. You edit a part's source like any other model's: select it, press
`Tab` and choose **Edit model**, **Make source** or **Pick source**.

In Blender's outliner you'll see:

- **`BB_Layout`**: models and units. A model or a unit that is inside another
  one in Godot (gear on a character, a crate on a body) is its child in
  Blender too, so it moves with it. A unit's own geometry (walls, floor) is
  shown on the unit: clicking it selects the unit.
- **`BB_Locked`**: real geometry of everything else in the scene (characters
  without models, terrain, lights, markers). You can select it and focus on it,
  but not move it.

Objects you add in Blender without a `bb_id` are helpers. They aren't sent to
Godot and disappear the next time you open the scene.

Mark or unmark nodes manually with
`Project ▸ Tools ▸ Blenderang ▸ Mark selection / Unmark selection`. Any `Node3D`
can be marked; one that isn't a `.glb` / `.fbx` instance becomes a unit. An
unmarked node stays unmarked: opening the scene again doesn't mark it back.
A `bb_id` inside an instanced scene belongs to that scene and is ignored in the
scenes that instance it.

### Reload from Godot

**Reload from Godot** in the Blender panel asks the Godot editor for a fresh
manifest of the scene, the same as clicking **Blender** in Godot again, and
rebuilds the scene from it. Changes you haven't sent are discarded. Godot has
to be running with Blenderang enabled; it opens the scene if needed and saves
it. Blender waits up to 30 seconds and says why if Godot doesn't answer.

### Where model sources live

Blenderang looks for the source `.blend` **next to the asset, with the same
name**:

```
levels/castle/castle.glb     ← used by the game
levels/castle/castle.blend   ← source for editing
```

#### Shared models folder

If your team keeps the source `.blend` files in their own folder outside the
game project (for example a separate git repository), tell Blenderang where
that folder is on your disk:

- in Godot: `Project ▸ Tools ▸ Blenderang ▸ Set models folder…`
- in Blender: **Models folder** at the bottom of the Blenderang panel

Everyone can keep the folder somewhere else; the location is saved only for
you (`.pipeline/local/settings.json`). When a model has no `.blend` next to its
asset, Blenderang searches the folder for `<asset name>.blend` at any depth
(case-insensitive, hidden folders like `.git` skipped). If several files have
that name, the one at the asset's mirrored path wins, otherwise the first
alphabetically, and Blender warns about it.

The models folder mirrors the project's `assets/` folder (set in
`Project Settings ▸ Blenderang ▸ Models ▸ Project Folder`): the mirrored path
of `res://assets/levels/castle/castle.glb` is
`<models folder>/levels/castle/castle.blend`. Assets outside `assets/` keep
their whole path (`res://levels/castle.glb` → `<models folder>/levels/castle.blend`).

With a models folder set, **Make source** creates the new `.blend` in it, at
the mirrored path, instead of next to the asset in the game project.

#### Picking a source by hand

If your source is somewhere else, pick it by hand with **Pick source** in
Blender (model list, **Detail** or `Tab` on the model), or in Godot with
`Project ▸ Tools ▸ Blenderang ▸ Pick source .blend for selection…` or
**Pick source .blend…** on a model in the FileSystem dock. The file browser
starts in the models folder when one is set.

| where the picked `.blend` is | stored in | who sees it |
|---|---|---|
| inside the project | `<asset>.bbsrc` next to the asset | everyone, via git |
| inside the models folder | `<asset>.bbsrc` as `models://<path in the folder>` | everyone who has the folder set |
| anywhere else | `.pipeline/local/sources.json` | only you |

The order is: your personal pick, then `<asset>.bbsrc`, then the `.blend` next
to the asset, then the name search in the models folder.

### Export settings

A model in a `.blend` is a **collection with a glTF exporter** (Blender's own
Collection Exporter, `Properties ▸ Collection ▸ Exporters`). The exporter's path
decides which asset it is; the collection can have any name. Blenderang
doesn't add settings of its own: what you set in the exporter is what's
exported, and it's saved in the `.blend`. The panel lists the file's models
with the `.glb` each exports to; the folder button next to it picks another
file in the Godot project (a model without a path shows **Set path…**). Click a
model to show its exporter with all of Blender's glTF options, including
**Export All** to re-export without saving. This works for a collection
excluded from the view layer too, which Blender can't make active.

Blender's glTF add-on hides *Include ▸ Limit to* for collection exporters, yet
the exporter still honours *Selected*, *Visible* and *Renderable Objects*;
the panel shows these three below the exporter. *Active Collection* and
*Active Scene* don't apply: the collection is what gets exported.

The exporter's path is absolute and differs on every disk, so Blenderang also
stores it on the collection as a `res://` path and points the exporter at the
project wherever it lies on your disk when the file opens.

*Apply modifiers* is on for every exporter of a linked `.blend`, so booleans
end up in the `.glb`: the ones Blenderang adds and the ones you add in Blender's
Collection Exporters (switched on when the file opens or saves). Once you set it
yourself, it stays as you set it.

**Several models in one `.blend`:** give each its own collection with its own
exporter. `Ctrl+S` exports all of them, and each asset in Godot links the
collection that exports it. Several exporters on one collection export the
same model several times (say `.glb` and `.fbx`). A duplicated collection
gets no path (Blender clears it): set its own with **Set path…**. The panel
warns when two models export the same file.

Helper objects that shouldn't end up in the `.glb` (boolean cutters, guides)
go in a separate collection without an exporter, *next to* the model
collection, not inside it. Modifiers still use them, and they don't show up
when the model is linked into a scene.

In a scene opened from Godot, a model shows only the objects its `.glb`
contains, matched by name: a collection that exports with *Limit to: Visible
Objects* while it also holds a hidden character shows just the exported sword.
Until the `.glb` is exported from the source (or when none of its names match),
the whole collection is shown.

Sources from before this worked by the collection's name: if no exporter
writes the asset, the collection named after it (`crate` for `crate.glb`) is
used, otherwise the first one, and it gets an exporter when you edit it.

> **Shape keys:** glTF export drops shape keys on meshes that have
> modifiers when *Apply modifiers* is on. Turn it off for that model if you
> need them.

### Terrain3D (preview only)

Blenderang is partially compatible with
[Terrain3D](https://github.com/TokisanGames/Terrain3D). The terrain is baked
to a mesh plus a top-down colour map so you can see it and place things on it
in Blender. It's locked there: changes to the terrain itself are never sent
back, so keep sculpting and painting in Godot.
Resolution is set in `Project Settings ▸ Blenderang ▸ Terrain`:

| setting | default | options |
|---|---|---|
| `mesh_spacing_m` | 8 m | 1, 2, 4, 8, 16, 32 m |
| `texture_size` | 2048 px | 1024 – 8192 px |

The bake is cached and only redone when the terrain or settings change.

### Files Blenderang creates

Everything lives in `.pipeline/` in your project (it has a `.gdignore`).
`<key>` is the scene's file name plus a hash of its full path
(`res://levels/main.tscn` → `main-1a2b3c4d`), so two `main.tscn` in different
folders never share files:

| file | what |
|---|---|
| `<key>.json` | manifest: ids and transforms of the scene's nodes |
| `<key>.last.json` | baseline: the layout both sides last agreed on |
| `<key>.context.glb` | locked context geometry for Blender |
| `<key>.terrain.*` | terrain bake cache |
| `<key>.<request>.reload` | one *Reload from Godot* request, removed once Godot answers |
| `local/` | your personal settings, never committed |
| `local/launch.<id>.json` | how far Blender got opening a scene, removed once it's open |

Shared files never contain paths that exist only on your disk. You can commit
`.pipeline/` or ignore it; everything in it can be rebuilt.

## Limitations

- Grass and trees placed with MultiMesh (e.g. ProtonScatter) aren't shown in
  Blender.
- *Make source* goes through `.glb`, so it keeps meshes, UVs, armatures and
  basic materials, but not shader node setups or modifiers.
- Terrain3D terrain is a read-only preview in Blender, shown as an unlit
  colour map because its shader can't be reproduced there.
- macOS is untested.

## Troubleshooting

| problem | fix |
|---|---|
| Clicking **Blender** does nothing | Check the Blender path in Editor Settings. |
| Blender opens without the scene | The progress panel in Godot, a popup and the *Blenderang* sidebar tab in Blender say why (missing or broken manifest, extension not enabled or older than the Godot plugin). |
| A model shows as an empty axis | Its `.glb` failed to load. The panel lists the error in red. |
| My edits didn't come back to Godot | Only nodes with `bb_id` are updated, and units only move. Check that the node is marked. |
| A Blender change was skipped with a *conflict* warning | Godot changed the same node since the last send (moved or deleted it); Godot's version wins. Godot-only edits are never reverted by a send. |
| A model removed in Blender is still in Godot | It has Godot-authored children (socket, script, trigger). Remove it in Godot, or move them out first. |

## Running the tests

```sh
python tests/run_tests.py                  # everything, ~40 s
python tests/run_tests.py --only blender   # one suite
python tests/run_tests.py --release        # everything; a skipped check fails
python tests/run_tests.py --regen-fixtures # regenerate test scenes
```

You need Python 3, Godot and Blender (on `PATH`, in `$GODOT` / `$BLENDER`, or
passed with `--godot` / `--blender`). For the Godot Windows ZIP, point
`--godot` at the `_console.exe` executable. Run the GUI suite from an
interactive Windows desktop session or with `Xvfb` installed on Linux.
On Windows, the GUI suite opens and closes a Blender window.
Tests run in an isolated copy under `tests/.work` (or `$BB_TEST_WORK`) with
their own Godot and Blender config, so they never touch your settings or your
game project. A plain run exits 0 with skipped suites (no Xvfb, no Terrain3D)
and says so; only `--release` proves everything ran.

## Releasing

1. Set the same version in `addons/blenderang/plugin.cfg` and
   `tools/blenderang/blender_manifest.toml`.
2. `python tests/run_tests.py --release` must pass. CI doesn't run it (it
   needs Godot and Blender); the tag workflow only checks versions.
3. Commit, tag and push: `git tag vX.Y.Z && git push github main vX.Y.Z`.

The [Release workflow](.github/workflows/release.yml) builds
`blenderang-godot-X.Y.Z.zip` and `blenderang-blender-X.Y.Z.zip` and attaches
both to the GitHub release of the tag. It fails if the tag and the two
versions don't match. The Asset Library serves the tagged repository itself;
`.gitattributes` keeps the tests and the Blender extension out of that download.

## Contributing

Bug reports and pull requests are welcome. Please open an
[issue](https://github.com/Martin3225/Blenderang/issues) first for anything
big. This is a small hobby project, so replies may take a while.

## License

- Godot plugin (`addons/blenderang/`): [MIT](LICENSE)
- Blender extension (`tools/blenderang/`): [GPL-3.0-or-later](tools/blenderang/LICENSE),
  as required for Blender add-ons

Blender is a trademark of the Blender Foundation. Godot is a trademark of
the Godot Foundation. Blenderang isn't affiliated with either.
