# myMessages

Use AltivecIntelligence's declarative products and generated app resources.
The root Makefile supports host Go server targets and container native targets.

## Boundaries

- Portable C in `source/shared/mm_*.{c,h}` owns HTTP, JSON, SQLite, sync, and HTML.
  It may use portable libraries/POSIX, never Apple/Darwin frameworks.
- `MMStore.m` and `MMRows.m` are the sanctioned Objective-C bridges. UI code
  imports only their Objective-C interfaces, not C engine/library headers.
- Mac and shared Objective-C use MRC, explicit ivars/accessors and bracket syntax.
  UIKit UI uses ARC. No object dot syntax, blocks, or GCD in shared/Tiger code.
- Compatibility helpers have XP prefixes. Do not suppress warnings globally.
- Keep main-thread UI publication, bounded pages, cancellation, generation checks,
  and explicit observer/controller teardown. Network calls never run in cells.
- The Go server accesses Messages only via `imsg rpc`, never Apple's database.

## Safety and validation

Never send real messages or mark them read as a test. Native screenshots use
synthetic demo fixtures. Keep credentials, real message caches, screenshots,
SDKs, generated binaries and logs out of Git. Live reads are separate from tests.
Run portable checks, all relevant builds, analysis and package checks. Report
native OS/architecture validation separately from cross-build success.
Stage Mac runs below `~/Desktop`; clean only owned fixtures and retain logs.
