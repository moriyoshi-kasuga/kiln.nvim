# 0006. Support policy

Status: Accepted

## Context

kiln is developed by one maintainer who uses the latest stable Neovim and a
recent git. Supporting old versions means keeping code paths nobody runs and
holding back newer APIs. Following every release, on the other hand, makes
users upgrade for releases that change nothing for kiln. Users who cannot
upgrade yet can keep an earlier release of kiln, since releases are tagged.

## Decision

- **Neovim:** the minimum rises only when a newer release brings something
  kiln uses. Nightly is tested, but does not block a release.
- **git:** a single minimum, with no code paths for older versions. It rises
  when a feature needs a newer git.
- **Operating systems:** Linux and macOS, where kiln is used and tested.
  Other Unix-like systems are best effort. Windows is not supported: its
  paths, processes and shells would need code paths nobody runs.

## Consequences

- The current minimums are stated in the README and the help file, not here.
- Raising a minimum changes the public interface.
