# Stable project paths and non-destructive archiving

Project renames change the display name, not the directory. Archiving records reversible metadata without moving or deleting files. Existing folder paths are intentionally stable because CAD includes, shared libraries, and electronics references can depend on them; automatic directory reorganization would trade that stability for cosmetic alignment between names and folders.

A duplicate owns copies of the source folder's files while dependencies outside that folder stay linked. Neither duplication nor UI initialization migrates existing projects. Project lifecycle operations are explicit user actions, not agent file edits.
