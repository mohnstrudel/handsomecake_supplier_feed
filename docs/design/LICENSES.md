# Licences of what the admin interface's look brings along

Two things in the look of the admin interface were not made here. Both are
served by the application itself; nothing is loaded from their projects at
run time.

| What | Where it lives | From | Licence |
| --- | --- | --- | --- |
| The fonts Barlow and Barlow Condensed, five files | `app/assets/fonts/` | Barlow 1.422, <https://github.com/jpt/barlow/tree/1.422/fonts/woff2>, committed unchanged. The files and their SHA-256 are below (`spec/assets/stylesheet_build_spec.rb` holds them). | SIL Open Font License 1.1 |
| The icons, as path data | `Admin::IconHelper::ICONS` (`app/helpers/admin/icon_helper.rb`) | Lucide 1.94.0, <https://github.com/lucide-icons/lucide/tree/1.94.0/icons>, the inner shapes of each icon's SVG file, copied under the name Lucide gives the icon in that version, unchanged but for one attribute (below). | ISC; MIT for the icons derived from Feather |

The logo (`app/assets/images/logo.svg`) is the application's own drawing.

| Font file | SHA-256 |
| --- | --- |
| `Barlow-Regular.woff2` | `2a74a99f47e8234a4bf31a1e63b7bc2d8edf7ab069cd90b89fcd9c0bed7332f0` |
| `Barlow-Medium.woff2` | `8f6ce1b19d88ad3eb7b435758e111c3a7b295e15c6e631abc6b3057f4754f1ae` |
| `Barlow-SemiBold.woff2` | `fb08e02f3c06ae4749e5e8fe745ff46815b20169eaf295f11efdc41eb9e66c6e` |
| `BarlowCondensed-SemiBold.woff2` | `21a97c42410e968fbb5bd5d413ad1da01c21d1efce0eb51f03cdcbc899c51459` |
| `BarlowCondensed-Bold.woff2` | `b8c0e6116eab19c30e2529326bc6a459e7c851a9881acc7215dab22ec8014176` |

To update either: take the new release, replace the files (or the entries of
`ICONS`), change the version and the checksums here and in the spec, and read
the licence of the release again.

## Barlow: SIL Open Font License 1.1

```text
Copyright 2017 The Barlow Project Authors (https://github.com/jpt/barlow)

This Font Software is licensed under the SIL Open Font License, Version 1.1.
This license is copied below, and is also available with a FAQ at:
http://scripts.sil.org/OFL

-----------------------------------------------------------
SIL OPEN FONT LICENSE Version 1.1 - 26 February 2007
-----------------------------------------------------------

PREAMBLE
The goals of the Open Font License (OFL) are to stimulate worldwide
development of collaborative font projects, to support the font creation
efforts of academic and linguistic communities, and to provide a free and
open framework in which fonts may be shared and improved in partnership
with others.

The OFL allows the licensed fonts to be used, studied, modified and
redistributed freely as long as they are not sold by themselves. The
fonts, including any derivative works, can be bundled, embedded,
redistributed and/or sold with any software provided that any reserved
names are not used by derivative works. The fonts and derivatives,
however, cannot be released under any other type of license. The
requirement for fonts to remain under this license does not apply
to any document created using the fonts or their derivatives.

DEFINITIONS
"Font Software" refers to the set of files released by the Copyright
Holder(s) under this license and clearly marked as such. This may
include source files, build scripts and documentation.

"Reserved Font Name" refers to any names specified as such after the
copyright statement(s).

"Original Version" refers to the collection of Font Software components as
distributed by the Copyright Holder(s).

"Modified Version" refers to any derivative made by adding to, deleting,
or substituting -- in part or in whole -- any of the components of the
Original Version, by changing formats or by porting the Font Software to a
new environment.

"Author" refers to any designer, engineer, programmer, technical
writer or other person who contributed to the Font Software.

PERMISSION AND CONDITIONS
Permission is hereby granted, free of charge, to any person obtaining
a copy of the Font Software, to use, study, copy, merge, embed, modify,
redistribute, and sell modified and unmodified copies of the Font
Software, subject to the following conditions:

1) Neither the Font Software nor any of its individual components,
in Original or Modified Versions, may be sold by itself.

2) Original or Modified Versions of the Font Software may be bundled,
redistributed and/or sold with any software, provided that each copy
contains the above copyright notice and this license. These can be
included either as stand-alone text files, human-readable headers or
in the appropriate machine-readable metadata fields within text or
binary files as long as those fields can be easily viewed by the user.

3) No Modified Version of the Font Software may use the Reserved Font
Name(s) unless explicit written permission is granted by the corresponding
Copyright Holder. This restriction only applies to the primary font name as
presented to the users.

4) The name(s) of the Copyright Holder(s) or the Author(s) of the Font
Software shall not be used to promote, endorse or advertise any
Modified Version, except to acknowledge the contribution(s) of the
Copyright Holder(s) and the Author(s) or with their explicit written
permission.

5) The Font Software, modified or unmodified, in part or in whole,
must be distributed entirely under this license, and must not be
distributed under any other license. The requirement for fonts to
remain under this license does not apply to any document created
using the Font Software.

TERMINATION
This license becomes null and void if any of the above conditions are
not met.

DISCLAIMER
THE FONT SOFTWARE IS PROVIDED "AS IS", WITHOUT WARRANTY OF ANY KIND,
EXPRESS OR IMPLIED, INCLUDING BUT NOT LIMITED TO ANY WARRANTIES OF
MERCHANTABILITY, FITNESS FOR A PARTICULAR PURPOSE AND NONINFRINGEMENT
OF COPYRIGHT, PATENT, TRADEMARK, OR OTHER RIGHT. IN NO EVENT SHALL THE
COPYRIGHT HOLDER BE LIABLE FOR ANY CLAIM, DAMAGES OR OTHER LIABILITY,
INCLUDING ANY GENERAL, SPECIAL, INDIRECT, INCIDENTAL, OR CONSEQUENTIAL
DAMAGES, WHETHER IN AN ACTION OF CONTRACT, TORT OR OTHERWISE, ARISING
FROM, OUT OF THE USE OR INABILITY TO USE THE FONT SOFTWARE OR FROM
OTHER DEALINGS IN THE FONT SOFTWARE.
```

## Lucide: ISC License, and the MIT License for the icons derived from Feather

Of the icons in `Admin::IconHelper::ICONS`, these are derived from Feather:
`arrow-down`, `arrow-left`, `arrow-right`, `arrow-up`, `calendar`, `check`,
`chevron-down`,
`chevron-left`, `chevron-right`, `ellipsis`, `external-link`, `info`,
`lock`, `log-out`, `plus`, `search`, `shopping-bag`, `x`, `zoom-in`.

The dashboard (#77, PR 2) added eleven icons of the same version: `box`,
`calendar`, `file-x`, `flag`, `git-merge`, `image`, `search`,
`shopping-bag`, `sparkles`, `store`, `tag`.

The product lists (#77, PR 3) added two, unchanged, neither of them derived
from Feather: `list` (the switch "List · Grid") and `sliders-horizontal`
("More filters").

The product page (#77, PR 4a) added seven, unchanged: `arrow-left` ("Back
to products"), `cpu` (the card "AI usage"), `lock` (a locked field),
`zoom-in` (the large view of an image), `copy` ("Copy key"), `ellipsis`
(the menu "More") and `play` (the main action). Four of them are derived
from Feather: `arrow-left`, `lock`, `zoom-in`, and `ellipsis`, which is
Feather's `more-horizontal` under Lucide's name.

The foundation of the new look (#111) added five, unchanged: `arrow-up` and
`arrow-down` (a sorted column), `ruler` (a value a rule worked out), `truck`
(the supplier's value, and "Purchases" in the bar of a narrow screen) and
`user-round` (a person's value). `arrow-up` and `arrow-down` are derived from
Feather.

One change to a copied shape: the small circle of `tag` carries
`fill="currentColor"` in Lucide's file. The attribute is left out here,
because an icon of `ICONS` is drawn by its stroke alone and
`spec/helpers/admin/icon_helper_spec.rb` allows no fill; the dot is a ring
of half a unit's radius under a stroke of 1.75, so it looks the same.

```text
ISC License

Copyright (c) 2026 Lucide Icons and Contributors

Permission to use, copy, modify, and/or distribute this software for any
purpose with or without fee is hereby granted, provided that the above
copyright notice and this permission notice appear in all copies.

THE SOFTWARE IS PROVIDED "AS IS" AND THE AUTHOR DISCLAIMS ALL WARRANTIES
WITH REGARD TO THIS SOFTWARE INCLUDING ALL IMPLIED WARRANTIES OF
MERCHANTABILITY AND FITNESS. IN NO EVENT SHALL THE AUTHOR BE LIABLE FOR
ANY SPECIAL, DIRECT, INDIRECT, OR CONSEQUENTIAL DAMAGES OR ANY DAMAGES
WHATSOEVER RESULTING FROM LOSS OF USE, DATA OR PROFITS, WHETHER IN AN
ACTION OF CONTRACT, NEGLIGENCE OR OTHER TORTIOUS ACTION, ARISING OUT OF
OR IN CONNECTION WITH THE USE OR PERFORMANCE OF THIS SOFTWARE.

---

The following Lucide icons are derived from the Feather project:

airplay, alert-circle, alert-octagon, alert-triangle, aperture, arrow-down-circle, arrow-down-left, arrow-down-right, arrow-down, arrow-left-circle, arrow-left, arrow-right-circle, arrow-right, arrow-up-circle, arrow-up-left, arrow-up-right, arrow-up, at-sign, calendar, cast, check, chevron-down, chevron-left, chevron-right, chevron-up, chevrons-down, chevrons-left, chevrons-right, chevrons-up, circle, clipboard, clock, code, columns, command, compass, corner-down-left, corner-down-right, corner-left-down, corner-left-up, corner-right-down, corner-right-up, corner-up-left, corner-up-right, crosshair, database, divide-circle, divide-square, dollar-sign, download, external-link, feather, frown, hash, headphones, help-circle, info, italic, key, layout, life-buoy, link-2, link, loader, lock, log-in, log-out, maximize, meh, minimize, minimize-2, minus-circle, minus-square, minus, monitor, moon, more-horizontal, more-vertical, move, music, navigation-2, navigation, octagon, pause-circle, percent, plus-circle, plus-square, plus, power, radio, rss, search, server, share, shopping-bag, sidebar, smartphone, smile, square, table-2, tablet, target, terminal, trash-2, trash, triangle, tv, type, upload, x-circle, x-octagon, x-square, x, zoom-in, zoom-out

The MIT License (MIT) (for the icons listed above)

Copyright (c) 2013-present Cole Bemis

Permission is hereby granted, free of charge, to any person obtaining a copy
of this software and associated documentation files (the "Software"), to deal
in the Software without restriction, including without limitation the rights
to use, copy, modify, merge, publish, distribute, sublicense, and/or sell
copies of the Software, and to permit persons to whom the Software is
furnished to do so, subject to the following conditions:

The above copyright notice and this permission notice shall be included in all
copies or substantial portions of the Software.

THE SOFTWARE IS PROVIDED "AS IS", WITHOUT WARRANTY OF ANY KIND, EXPRESS OR
IMPLIED, INCLUDING BUT NOT LIMITED TO THE WARRANTIES OF MERCHANTABILITY,
FITNESS FOR A PARTICULAR PURPOSE AND NONINFRINGEMENT. IN NO EVENT SHALL THE
AUTHORS OR COPYRIGHT HOLDERS BE LIABLE FOR ANY CLAIM, DAMAGES OR OTHER
LIABILITY, WHETHER IN AN ACTION OF CONTRACT, TORT OR OTHERWISE, ARISING FROM,
OUT OF OR IN CONNECTION WITH THE SOFTWARE OR THE USE OR OTHER DEALINGS IN THE
SOFTWARE.
```
