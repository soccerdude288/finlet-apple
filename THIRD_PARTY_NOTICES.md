# Third-party notices

The code in this repository is under the [MIT License](LICENSE), except as noted here.

## In this repository

**BlurHash decoder.** `MovieTime/Core/BlurHash.swift` is adapted from the Swift decoder in
[woltapp/blurhash](https://github.com/woltapp/blurhash), which is under the MIT License:

> Copyright (c) 2018 Wolt Enterprises
>
> Permission is hereby granted, free of charge, to any person obtaining a copy of this software
> and associated documentation files (the "Software"), to deal in the Software without
> restriction, including without limitation the rights to use, copy, modify, merge, publish,
> distribute, sublicense, and/or sell copies of the Software, and to permit persons to whom the
> Software is furnished to do so, subject to the following conditions:
>
> The above copyright notice and this permission notice shall be included in all copies or
> substantial portions of the Software.
>
> THE SOFTWARE IS PROVIDED "AS IS", WITHOUT WARRANTY OF ANY KIND, EXPRESS OR IMPLIED, INCLUDING
> BUT NOT LIMITED TO THE WARRANTIES OF MERCHANTABILITY, FITNESS FOR A PARTICULAR PURPOSE AND
> NONINFRINGEMENT. IN NO EVENT SHALL THE AUTHORS OR COPYRIGHT HOLDERS BE LIABLE FOR ANY CLAIM,
> DAMAGES OR OTHER LIABILITY, WHETHER IN AN ACTION OF CONTRACT, TORT OR OTHERWISE, ARISING FROM,
> OUT OF OR IN CONNECTION WITH THE SOFTWARE OR THE USE OR OTHER DEALINGS IN THE SOFTWARE.

**Avatar pictures.** The images in `MovieTime/Core/Avatars/Avatars.xcassets` were made for this
app with an OpenAI image model.

## Not in this repository

Two libraries are downloaded by scripts and linked when you build. They keep their own licenses.

**VLCKit 4.0.0a26**, by VideoLAN, plays Live TV in Finlet and FinletTV. It is under the
[GNU LGPL 2.1](https://www.gnu.org/licenses/old-licenses/lgpl-2.1.html).
`scripts/fetch-vlckit.sh` downloads VideoLAN's own build, keeps the iOS and tvOS arm64 parts
and saves the license text beside it in `Vendor/VLCKit/COPYING.txt`. It is a dynamic framework,
embedded in the app as a separate file and not modified in any other way. Source code:
<https://code.videolan.org/videolan/VLCKit>. If you give someone a build of these apps, the
LGPL's terms apply to VLCKit: include its license and notice, offer its source, and let people
replace the library.

**Google Cast iOS sender SDK 4.8.4**, by Google, does the casting in MovieTime and Finlet. It is
proprietary, under the
[Google Cast SDK terms](https://developers.google.com/cast/docs/terms), and includes Google's
fonts and logos. `scripts/fetch-googlecast.sh` downloads it.
