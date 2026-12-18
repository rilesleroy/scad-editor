# CAD Product Workspace

The workspace organizes a physical product's design material and the tools used to develop it.

## Language

**Project**:
One product containing its models, electronics, documentation, and supporting assets. Related parts of the same product belong together rather than becoming separate projects merely because they use different design tools.
_Avoid_: Workspace, model, collection

**Model**:
An evaluable design within a project. A product may contain several models.
_Avoid_: Project, part

**Part**:
A named component of a model, which may be included in a product's printable exports.
_Avoid_: Project, model

**Shared library**:
Design material reused by multiple projects. Duplicating a project retains its links to shared libraries instead of making private copies of them.
_Avoid_: Owned project files

**Archived project**:
A project hidden from the active project list but available for restoration. Archiving is not deletion and does not move its files.
_Avoid_: Deleted project, trash

**Workspace**:
The arrangement of editing tools and panels, independent of which product project is selected.
_Avoid_: Project
