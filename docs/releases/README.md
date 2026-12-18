# Release notes

`release.yml` uses `docs/releases/<tag>.md` (for example `v0.2.5.md`) as the notes for that tag, if the file exists when the tag is pushed. Otherwise GitHub generates notes from the merged pull requests. Releases are immutable once published, so write the file before tagging.
