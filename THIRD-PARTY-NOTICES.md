# Third-party notices and release exclusions

This is an inventory of known dependencies and notices, not a permission grant.
Check the precise versions and the accompanying files of any distributed build
before adding items to this list or to an installation package.

| Item | License or provenance | Distribution status |
|---|---|---|
| Modified Wine 11.17 `winemac.so` | [Wine LGPL 2.1 or later](https://github.com/wine-mirror/wine/blob/master/LICENSE); a Boreal patch is present, but complete corresponding source and build materials were not verified for the bundled binary. | Exclude from the first public build unless the corresponding-source and notice obligations are met. |
| Legacy DirectDraw wrapper (`ddraw.dll`) and Boreal Windows helpers | The wrapper uses static MinGW components; helper binary-to-source and toolchain mapping is incomplete. | Verify exact source revisions, toolchain notices and dependencies before redistribution. |
| Witcher 3 FidelityFX proxy | [Upstream notice and source reference](ThirdParty/Witcher3GraphicsFix/ATTRIBUTION.txt), [MIT notice](ThirdParty/Witcher3GraphicsFix/LICENSE.txt). These do not license original game files. | Do not bundle the original game's loader or game assets. The experimental proxy is excluded from the minimal preview build. |
| Apple Game Porting Toolkit / D3DMetal | [Apple's distribution and documentation page](https://developer.apple.com/games/game-porting-toolkit/). The license of Apple's sample-code repository does not establish permission to redistribute the evaluation binaries. | Not included in the audited fresh application bundle; do not redistribute without the applicable version's terms. |
| Wine runtime, DXVK, DXMT, VKD3D-Proton, Winetricks, OptiScaler | Separate projects with their own distribution terms. See [DXVK](https://github.com/doitsujin/dxvk/blob/master/LICENSE), [DXMT](https://github.com/3Shain/dxmt/blob/main/LICENSE), [VKD3D-Proton](https://github.com/HansKristian-Work/vkd3d-proton), [Winetricks](https://github.com/Winetricks/winetricks), and [OptiScaler GPLv3](https://github.com/optiscaler/OptiScaler/blob/master/LICENSE). | Not included in the audited fresh application bundle. Link to or import approved upstream packages; review the terms of each exact artifact if bundling is considered. |
| Controller art and interface sounds | MIT notices for Gamepad Asset Pack and gamepad-viewer are included with the relevant assets. Sound credits and CC0 provenance are recorded in the resource notices. | Retain upstream notices; store logos and the app icon need separate provenance and trademark review. |
| xEdit, Caprica, mods and old build artifacts | [xEdit MPL 2.0](https://github.com/TES5Edit/TES5Edit), [Caprica MIT](https://github.com/Orvid/Caprica); not a license for other programs or assets shipped beside them. Some mod archives and old application bundles remain in repository history. | Exclude development archives, old bundles, mods of unverified provenance and log/profiling files from releases. Review already-public material separately. |

Do not redistribute games or their installers through this project unless a
separate right to do so is documented. Report possible attribution, licensing
or provenance issues through the project's GitHub contact route, without
posting any private logs or files.
