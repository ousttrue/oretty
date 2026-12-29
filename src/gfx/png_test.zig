//! 全種類の画素の形を、別の実装（Python の zlib で組み立てたもの）と突き合わせる。

const std = @import("std");
const testing = std.testing;
const png = @import("png.zig");

/// crc は、展開した RGBA のもの
const cases = [_]struct { png: []const u8, crc: u32, width: u32, height: u32 }{
    .{ .png = "iVBORw0KGgoAAAANSUhEUgAAAAkAAAAHAQAAAADy4FrNAAAAA3RFWHRhAGLcSaI7AAAADklEQVR4nGMyZmCxO8sg3sB8LJs5ySMAAAAPSURBVIJFt4EldC1DFgMAM54FHvDDdrUAAAAASUVORK5CYII=", .crc = 0xbfe20164, .width = 9, .height = 7 },
    .{ .png = "iVBORw0KGgoAAAANSUhEUgAAAAkAAAAHAQAAAAGF52pbAAAAAnRSTlMAAHaTzTgAAAADdEVYdGEAYtxJojsAAAATSURBVHicY2BgYGBZwHiAOYFlB5MD0wETPNCDAAAAFElEQVQmBZYAFgZmmSLGfYeYOBkAW9gGIPB0+fkAAAAASUVORK5CYII=", .crc = 0x7cbbfe0b, .width = 9, .height = 7 },
    .{ .png = "iVBORw0KGgoAAAANSUhEUgAAAAkAAAAHAgAAAAC1QCAdAAAAAnRSTlMAApidrBQAAAADdEVYdGEAYtxJojsAAAASSURBVHicY1y+qJzZ9tdbRvV2IcY9EiLND4MAAAATSURBVG9YxC/cYbI948DEeeAAAJ3QCwhJXGCiAAAAAElFTkSuQmCC", .crc = 0x289f9984, .width = 9, .height = 7 },
    .{ .png = "iVBORw0KGgoAAAANSUhEUgAAAAkAAAAHAgAAAAHCRxCLAAAAAnRSTlMAAQGU/a4AAAADdEVYdGEAYtxJojsAAAAWSURBVHicYyxgcWBawCLA2MAs8INJ34FZgunffgTNAAAAF0lEQVQ10yyGNUwnNzcwWHYfYOn+wQAAoooKwqPf4RwAAAAASUVORK5CYII=", .crc = 0x6f2c10f9, .width = 9, .height = 7 },
    .{ .png = "iVBORw0KGgoAAAANSUhEUgAAAAkAAAAHBAAAAAA6ANW9AAAAAnRSTlMAA++anIIAAAADdEVYdGEAYtxJojsAAAAaSURBVHicASoA1f8BPv7+9sAAR8EjxQABo2D2mX4A9+UWKAAAABtJREFUczGlJ1AAfsi8vSAESQ0XbSAD8Gv2sByQ8BGwo6mIUQAAAABJRU5ErkJggg==", .crc = 0xa3ce2eee, .width = 9, .height = 7 },
    .{ .png = "iVBORw0KGgoAAAANSUhEUgAAAAkAAAAHBAAAAAFNB+UrAAAAAnRSTlMADQgisYUAAAADdEVYdGEAYtxJojsAAAAdSURBVHicY7zGwsDUasCQz3yb4f25ApZ9ngEMnT0slaKMsOU/CgAAAB1JREFUURUMa/QZoqu+3E9gUGvPcBVgYeIKe7QbAIXXEDKnO4rUAAAAAElFTkSuQmCC", .crc = 0xd4b94cd5, .width = 9, .height = 7 },
    .{ .png = "iVBORw0KGgoAAAANSUhEUgAAAAUAAAAHCAAAAADlzNgyAAAAAnRSTlMAvLREMp8AAAADdEVYdGEAYtxJojsAAAAaSURBVHicASoA1f8DvIgkPPMBrY3CuGoDQPWg24EDDcDeRAAAABtJREFUnZ3y/ycC71oook0EyMHJTCYDeSbGVBivQhNBLZRo9QAAAABJRU5ErkJggg==", .crc = 0xbf95d015, .width = 5, .height = 7 },
    .{ .png = "iVBORw0KGgoAAAANSUhEUgAAAAUAAAAHCAAAAAGSy+ikAAAAAnRSTlMAfsEukQMAAAADdEVYdGEAYtxJojsAAAAeSURBVHicATEAzv8EfgLlA8sCAKoAVwGKryUB0NFdALXOAtYH7EYAAAAeSURBVH5rAGNbBGHaBCORSjsUBD0hygj9A1AT1KS3mM0RG5A+lWQAAAAASUVORK5CYII=", .crc = 0xbd3e4d1f, .width = 5, .height = 7 },
    .{ .png = "iVBORw0KGgoAAAANSUhEUgAAAAUAAAAHEAAAAAC1XARxAAAAAnRSTlNjCtiWHEIAAAADdEVYdGEAYtxJojsAAAAsSURBVHicAU0Asv8DYwo7d9y72vXI6AGRBr0c90mqzz40A9Hm2ouPB6RD1WIE5l8KqXYrBgAAACxJREFUnfU3LosxQwKxvjsdfFVs9IDVA1fo8CbXUU77mBcEwi2PUjhEli02/p0KI/+Y0F/xAAAAAElFTkSuQmCC", .crc = 0x8ab87610, .width = 5, .height = 7 },
    .{ .png = "iVBORw0KGgoAAAANSUhEUgAAAAUAAAAHEAAAAAHCWzTnAAAAAnRSTlMizq39ZK8AAAADdEVYdGEAYtxJojsAAAAvSURBVHicAVQAq/8AIs4Em/sBAWFIFANqsQQavwFcdrebqM0BV27/uvEkANge+mAEEQmJbkvthAAAADBJREFUBABrAb1AAM63DhIDC/foS3TlWGd6LQG98ChO1NwUn6XjAi6TfsCYWp5umcVOqCLfaZAaLwAAAABJRU5ErkJggg==", .crc = 0xb67a39a3, .width = 5, .height = 7 },
    .{ .png = "iVBORw0KGgoAAAANSUhEUgAAAAUAAAAHCAIAAABPxRC5AAAABnRSTlMAegDOABRcL5DIAAAAA3RFWHRhAGLcSaI7AAAAPUlEQVR4nAFwAI//AXrOFFEu+aV/I1d3MY242gCxPxqUjO6Z+n+ID6ywoi8CbJ8TbakhlQ/YiudvsAc3A+Y/3zmgPQp6mgAAAD5JREFUQSy8nz9/sL9EDwDOWcW3XrnU4HXj9rCJVsYCK7yJoK02W1EuliZoXZjkAsTr1gzBRn5ulW0NU5UqpJBiNRruNNPcAAAAAElFTkSuQmCC", .crc = 0xf0d32937, .width = 5, .height = 7 },
    .{ .png = "iVBORw0KGgoAAAANSUhEUgAAAAUAAAAHCAIAAAE4wiAvAAAABnRSTlMAcADWAKNRr1yOAAAAA3RFWHRhAGLcSaI7AAAAQUlEQVR4nAF3AIj/AnDWowKCKzcA0ffQH/EUAygVOQP1VBUC7Zkn+CS6f7MfA23bVtOZwVO5gAFg71qsRAwArrFi2CJtAt2jID4AAABBSURBVEJgMzYrKQPW8Ueu/FoB7sxySSw/l+yHx/+K1FhBAKt43OArgG+lVGlv7da8YQMOLh9ak437LjEHmowvF4gH+jRb1MW2ggAAAABJRU5ErkJggg==", .crc = 0xba3a947a, .width = 5, .height = 7 },
    .{ .png = "iVBORw0KGgoAAAANSUhEUgAAAAUAAAAHEAIAAAAfVcz6AAAABnRSTlMKrVTaGbtESJTfAAAAA3RFWHRhAGLcSaI7AAAAcklEQVR4nAHZACb/AwqtVNoZu/unPv3iGbU2hY6awKCeAlxyv4lEXlygPwKjhMZlF03mazcimIrJ4UaGxSWLVU8anEwJRk41Nr0D/rFxiC1xNpEeLN8958cz+8kZjQCuDsJHC9F6u2rvA6rLfqc1N8M5qczYTLWSuj2WAAAAcklEQVQwAmqTZoXVxQUEDSUBm2L8EAMm0/EHdgO02b2+b2SxIlPaGQy1lWN3uR2vp7HjfL8Aj0iJCDR13tAm1b4bETr5WOVLY+KfbLEMXL3EQMsMAaHkGT2KsczK+igYejXTtZXuMHCye1tFVW7qkE1T5KwYZfEgGd+MAAAAAElFTkSuQmCC", .crc = 0xd0c57444, .width = 5, .height = 7 },
    .{ .png = "iVBORw0KGgoAAAANSUhEUgAAAAUAAAAHEAIAAAFoUvxsAAAABnRSTlMCv5B7I4V3Zl+EAAAAA3RFWHRhAGLcSaI7AAAAdUlEQVR4nAHgAB//AgK/kHsjhQH5IVYJSdYACu2w1OKHW+GZ+lX5BOxsiSWULADic0xY6ZkBTdVttMPIED2gwsz47UyKmLE5Awn1t+uAf189bDoHazdc0oQZxAHczIkF9zc8VtBngZYDyGqZ1EyBDgWomps5ANCW7ZpQsMURAAAAdklEQVScV8SRZqKXVgCm1krsb+Oi4beFsCIDTL1bF+9GpTXXUtGtY08Zwzjn9uSSwjPsFdr8BejzAnioWVk4IZe3/3B1FYBe2f4hnca6FjaXSPM0VUPaDACiQIgiZ5tCwhsrHSfRjlsTOqgHIFDfPrnOir+XjN79EGz17cpqUAAAAABJRU5ErkJggg==", .crc = 0x12772e26, .width = 5, .height = 7 },
    .{ .png = "iVBORw0KGgoAAAANSUhEUgAAAAkAAAAHAQMAAADgVfUjAAAABlBMVEWrWuIaI9WByHGnAAAAA3RFWHRhAGLcSaI7AAAADklEQVR4nGM+I8WUxMDwq4FBoVNJ+UEAAAAPSURBVIHhOANzkRiTWQMAPTIFclhi3LcAAAAASUVORK5CYII=", .crc = 0x7fea421e, .width = 9, .height = 7 },
    .{ .png = "iVBORw0KGgoAAAANSUhEUgAAAAkAAAAHAQMAAAGXUsW1AAAABlBMVEXdmN+SMSp399HaAAAAAXRSTlN9blLV5wAAAAN0RVh0YQBi3EmiOwAAABNJREFUeJxjYmBiYGpgOsDYwGTBaMC4gQrVpnQAAAAUSURBVKmBxYBxAeMVHQZzBuY+HQBYQgYyyh73iwAAAABJRU5ErkJggg==", .crc = 0x6a87d149, .width = 9, .height = 7 },
    .{ .png = "iVBORw0KGgoAAAANSUhEUgAAAAkAAAAHAgMAAACn9Y/zAAAADFBMVEX3a266dlnJ2Vqa4r9pv9QFAAAAAnRSTlMzPK2X1I8AAAADdEVYdGEAYtxJojsAAAASSURBVHicY+HnWcqSX3aGOfLqZJaQZQl+1/8AAAATSURBVA7MTl4nGSMLtjPen9kBAIO3Clbq+Og8AAAAAElFTkSuQmCC", .crc = 0x7b5bc224, .width = 9, .height = 7 },
    .{ .png = "iVBORw0KGgoAAAANSUhEUgAAAAkAAAAHAgMAAAHQ8r9lAAAADFBMVEXGocuMIfWNoHWFPGznxhuMAAAAAnRSTlPihh4AekMAAAADdEVYdGEAYtxJojsAAAAWSURBVHicY1FgdGBqYFzAeIHF8DyjrzHjT8YoCTiVAAAAF0lEQVRMJi1mfZYwrwUsEyQfMIR1MgAAnzoJUfDvs58AAAAASUVORK5CYII=", .crc = 0x045091cf, .width = 9, .height = 7 },
    .{ .png = "iVBORw0KGgoAAAANSUhEUgAAAAkAAAAHBAMAAAAotXpTAAAAMFBMVEVaASOQ1FcDEKynuTQWbMYF46dy4ed5ArBudVDUyDHKoTp8lDEMzw2tcmToh8Nr2p0Ix9k9AAAACHRSTlODabcxhvXX9OBnVlQAAAADdEVYdGEAYtxJojsAAAAZSURBVHicY1HdtzFgDWN4UuWBfyxq7vz87xkYd86aTNRQAAAAGklEQVT/OYHJo7gkbwKTsKTYCgaW5Lxmo0MAVFQPTTMiopoAAAAASUVORK5CYII=", .crc = 0x0d3b73c8, .width = 9, .height = 7 },
    .{ .png = "iVBORw0KGgoAAAANSUhEUgAAAAkAAAAHBAMAAAFfskrFAAAAMFBMVEVnrB16GM17xVyjMlvngtzXrsHcFLrJusiLcEZ0ZA/TNc309MHdZvLKHVILYzFGyjtRLAPVAAAACHRSTlNYo7BWcqcYOrPoOCYAAAADdEVYdGEAYtxJojsAAAAeSURBVHicATEAzv8CNQBAAMSwA20EJQKmksAAjJ6QATmbAwmZWikAAAAeSURBVKebAkQiAhHeBG2N5qAgAXcwg2zKAvKkPKhwhXoRnTRtPKQAAAAASUVORK5CYII=", .crc = 0xb4a66636, .width = 9, .height = 7 },
    .{ .png = "iVBORw0KGgoAAAANSUhEUgAAAAUAAAAHCAMAAAD3eXfcAAADAFBMVEWiItCrlAr54uBW9wA9V731jsNl68DyubsFqPX95wXxJZxfdzpYWYWgKLkCcaoHG8JUNuey+ATr3ik3LitnNY8qqg5rGeETP22n45ukB2IHb95BsuPS8UWbkCd3VKrgx3uilaywV5e+JV7Fm+nP3G4zswO64RzqgP37YpgsJfjiylRnhkSGAFtmeeg8lLxiMwCm4Zr6FqOWW+v+n/OveyBnErolsQNbE/JQpzBXunrzHwV1o0iSf7KywEzo288d7c4LKYjWnLo/BFww0BbK2H8n3hWHvF7bstMKd7Z3xL21k1F0ugB9UPiGY0by4lTPgsPIL2nBNmu5toSbwd5OsCaSpI5jYsttbne/huV+PDgJ0xCfn7ZAQ4NY8sWFelL1KmO1Bvke1907yKHSmrXNJ+1jJIHgOocieLKOfqXQGSYAS2RzNma1VixWyukLNaVqw9RxNxctIptkXeNeLLMl+E5IeXP4js8fdpm1I1hRDeU4eTdYRKFs2QyWLeB/63k9z1JziDJA79ENxTp41lQtJ/IPWXmlqvDrlSc3tx8Kt6ESIluEPQ2Q8APXxBmAr0+0aCKkmcJPx4Mqbfoux5wkoX5jccntlElOAXtY6L7Uy+Caz8KbKKE2KMXYhe2YMXbo91M3wv1s4JgKk5UlRmAVFfTSxsDcB04CwNLmNX1aWr85tLEMnrkZjvuoAWjBEoEDKn+k8yP0ywPACZrnRc5+Tt4wIiU7fgl+paDkF9NzJq4583zDWaFXt76qM1viK69as3MvQvCb7ZQyyyFiNSV7gKFnWFc4T2SvpXkmWMwFfY+eGL7ovaqbrOEyrWOF93PknGW7NvM7/l2tTBmqH4wBeJu9hVvjQUyhum6epNkp1Xc/gjdGCPnghKSQapLMJwg82i1KUud7i6jbHcl6BcCMkIJQtAlxKFhAbibVBOLR8novp4SxDWx75PEL/uyvVawsswyA3+GgvzIPgkkwleOW5forj5cat9uNcq9PevNoviAHC/rZkMvAi7zoGtkyXX9NoLI7g2KwAAAAgHRSTlPt6jIpB9vh5+O2le63EINRPRksGJG/5uyjAgBonuibwHakzLdn/XlhbEIihumYRPE/18HvlHkX+C6EJnrAC+NExRk5/vHbqhGfPQaLt4x/MLck84InwOItAZ6kqqDORpq7jn/pOU+1fr4rt2mbYE4LK8g7HGn81bO6ec0m0MBlb1wWBucAAAADdEVYdGEAYtxJojsAAAAZSURBVHicY1Rw0rfewbxY+nLaMRZj95JZDiyBYvNL0XobAAAAGklEQVQKo5mU/itt2MyyYNF5i43MFnxXbHkAMXgO899tb7UAAAAASUVORK5CYII=", .crc = 0xb9b066b2, .width = 5, .height = 7 },
    .{ .png = "iVBORw0KGgoAAAANSUhEUgAAAAUAAAAHCAMAAAGAfkdKAAADAFBMVEXF8mYAvr0VH66jN2ruYYmlubLZ389fwITK/ZcJJeEzMjm/+oOLbTH09pP8CwRgetm75E2hk79kVYcA0i4kXMemc8oTFIR8F6o3JpGsbPE28IonZhRRbsskNA/F4A2M83JKueKn6Yy80MgazOkxvEELiWdcLIdH93yJP1aRWAqW+WfJCvFlhOgn58CXrvtvvjt0Ki0had0ybnpbVp8mW5CbTOe8GBRgtOasm8ASDLIBzM4qWVVIQ7qKKTRZ6HjGNBSOZ+KZFX2K6uxaoVtizV7aO+acUXB18WcUXnTPjqiclXcNk2WTuNjAonXmzGK3T7MZmCKD7To5bkisYW8Oj51rCsdNF5yqr1ngvoVxX4Q/WP+1vd/iwruuVRPB8ZvGJlblGiZXlnFIlUqcX5G4tiGoVdqhjhHw1+uXNlsT01P5z5Y8cT51rSjI1IJMYxWU/zf6hB1wSCnbEJSEkEeiC3NFf/3fHk206y3cMOh/d4psMAVUtiQBo+AxWkx9nEnAkWdEZB8303sh/U135kMzm94XDAwXfL8PhAM8/eE6fc8ZW80t8RlfgYh5k/K8o+QM2vHK5/yaJLxD0mNV8YmH4Lr92wMMIGO/w0wIfFJjPXSTXAn7fTkbfnhTWKGDBS49nnvWl0aE7qTK4jtw2A9aJEL2az014vMtvP4V3yRa1BBb07dYKNfMKLazbKiq/7naLQNf2VLj4znISrYl67vlmA6ZjpOI3a8r5mPlBTDXsHSCA4pt0gyi6IYzcYOSDD2yT70OkV9dYg7AFSqpOBcSpIr25C1pi/DkX5v3aEvK6yuK8uvsNEXS673ovbiLd7tnbWvzArRemxp7EQUu1rO2e5mR3sBKVo0HdtyRD/DtniDK31cb6Uz1+q0dYaY9u13YfwqAZXqG0bg7A3oJy3xTFG1T3HneoicAOnOOfSBCH9pld7bXHAAiexIm/0yMPtT9D7Yo8i83ogOkOLBDa5SaateorKXxfjxP0ClsvRBdaxV7iz9BWLfUPsPkxKaVJu6BtgV6xjidAAAAgHRSTlOsA7P5bZTXduhWMJPvQD7HGEnQPuskACinYB2YssDb1zE4FGPNkkTelUghfalaHw1hBVGDyXWmrj60jlwP9szB/CCezKUnQvIclgvMnb+zjdcm94WNfwKdoEGYZUbAHoME7qrAjb7P1tTnrdFzM8Ve4HZFbkz9PC77wQCPdPNL2laRFZwAAAADdEVYdGEAYtxJojsAAAAdSURBVHicY/RhsmGZw8qkxHyBUfUZCzNjExfLvQgWayeW08StYgAAAB1JREFUHXrMJ+xZmh2fBRexCHff1t/CfGqz8JwLADByD0mqWwHQAAAAAElFTkSuQmCC", .crc = 0xe8d88e84, .width = 5, .height = 7 },
    .{ .png = "iVBORw0KGgoAAAANSUhEUgAAAAUAAAAHCAQAAABqrk9lAAAAA3RFWHRhAGLcSaI7AAAALElEQVR4nAFNALL/AYyjxN/4iER8r/AApJK783gYYMeMoAPm/nxcbzqGL9CCAi5ufAWAQk4AAAAsSURBVMWDh06sEhIBUBi0dqEhzcG0MgRSqIrUaIN44ZYtAJoF4cuXu3DQeszl9yY/ClaEnQAAAABJRU5ErkJggg==", .crc = 0x7d62aaef, .width = 5, .height = 7 },
    .{ .png = "iVBORw0KGgoAAAANSUhEUgAAAAUAAAAHCAQAAAEdqX/zAAAAA3RFWHRhAGLcSaI7AAAAL0lEQVR4nAFUAKv/AeCdA7KxAHoBKOgDbqoCw18DQTNag3+fA3pQZ1agPwHGK0HKAXPrrtsZlFIAAAAwSURBVNoDifEU2AKk+ktgA392U+FyE5Wd7WMB6HfKlOFOlRuF7gOeyt5+NuFgU3QVzoQlf+XJa7UAAAAASUVORK5CYII=", .crc = 0xaf984f25, .width = 5, .height = 7 },
    .{ .png = "iVBORw0KGgoAAAANSUhEUgAAAAUAAAAHEAQAAAA6PpMmAAAAA3RFWHRhAGLcSaI7AAAAT0lEQVR4nAGTAGz/AKNZF1WrB1M/dEIFUyi6hFn5o6XlBCLZ1hAV5god8Pm/oAUOqjE31VuRAEc37w3tuIkx1W8pNJg5igg2NWDrBEQSZ6EJvll/9InKqAAAAE9JREFUyx7Ym9gHxLn5kHm3ATo3TSjlz3ES5+rFW22EkeIq/oRKA0KmQE6T9oDJi/FoN8Uab86tJQzyA/ecbDQKjxm07AYbcHjyjP4PRyzolmlDDKcd1DMAAAAASUVORK5CYII=", .crc = 0x736a8252, .width = 5, .height = 7 },
    .{ .png = "iVBORw0KGgoAAAANSUhEUgAAAAUAAAAHEAQAAAFNOaOwAAAAA3RFWHRhAGLcSaI7AAAAUklEQVR4nAGaAGX/AEU0PzMBo6vTLwJaDoewaAKWwwE78KSjA72iukQC4rq2I3+W4PorOCc/AawrT8qVkf5RQL9EyAFYvgbwUB1ZXAHPWQ0TGk1vVAMMV/138AAAAFNJREFUbwXJd5HGhQF1C70z0IfSdwPV5X1WtTlqp+Kk+XiYAKRGRUieKwQxYeZHTggufq7MJ31/LfGjL3nXWQJqbQ0oY7yDfl/6lAmNvEtt5E1rp3YKQidSdR86AAAAAElFTkSuQmCC", .crc = 0x77e2dbf0, .width = 5, .height = 7 },
    .{ .png = "iVBORw0KGgoAAAANSUhEUgAAAAUAAAAHCAYAAADAp4fuAAAAA3RFWHRhAGLcSaI7AAAAT0lEQVR4nAGTAGz/BNhrtwp0LxmRT+jeZP6odEcLQpbTAdByVUdgKCBcZg//wW9fPl8p1rtvAR6CWd3kfN3PC0nPGw+IZLXbdo1xAvhyEE7EUKb1y8AlnwAAAE9JREFUzdh96U74pzEVFvXVA7obYnPZvG09NavZ/RZ2tRZeHSgGAl4zpGUHZjpIClGhO9TMfjKrfl7MA2Tt4UnkHxNZTUx57watoPW+/DB3eHdD5wQj9iMAAAAASUVORK5CYII=", .crc = 0x0a5e1d18, .width = 5, .height = 7 },
    .{ .png = "iVBORw0KGgoAAAANSUhEUgAAAAUAAAAHCAYAAAG3oLd4AAAAA3RFWHRhAGLcSaI7AAAAUklEQVR4nAGaAGX/ADnNdE0BYh9jFwAcIfHOVKP4dgI7qn0KASuiKsQC42qEKs+8dlcAQukQBKJBNn9q0BSh+JtP2wKhH7y23HpjggPk8jSZFlt/lAI4GmF+8gAAAFNJREFUuTek07nkpgTDyD3M3t83MgRKnUk2bgA7HicXm2/3AuePPTU7eAB5IhhtCFn6ssX0MvS1zrbYmjOy6gCuVZthrTyJKV/P4GhCp5NzGBVth7FKRBXT5gHFAAAAAElFTkSuQmCC", .crc = 0xf445ad3a, .width = 5, .height = 7 },
    .{ .png = "iVBORw0KGgoAAAANSUhEUgAAAAUAAAAHEAYAAACQN1utAAAAA3RFWHRhAGLcSaI7AAAAlUlEQVR4nAEfAeD+A/shtmWAJq9O0DcPXlDYOooaCz2BAp0lKaKJ9uCzl6ALmXFe6xYdPwICd4mcLWGu3Cj4iMLoBgrqDiwJAlcpypc0vTjcF0ulkIvO/Q28N//aVQFR5HwT0OHIdGR2fxvpetqYCXunGqfWzn59P5cg9aZzSfKTvI1mFnD9BD/kl+/EqYk91Igwz4DIU3biAtyYCJUAAACVSURBVAYIEp0//L8OXvSyftQ8CKpJpvZkv40BJ9NSCy00gxhylB4Wqd/WfmxuDvKhWIgan43yMfLbBc7jt6tgL4nvQAE4cp5ZCLEvXOCsDFHoUsUz5m9jIb+mMR2I2SxogAdfmLJZuent6cgzALRuBfnA3RDsmzLdF/iHsYvdQmuMmt/URP7Oq/K3T+ePVMJX32ISOOW9A4zh9CB/nwAAAABJRU5ErkJggg==", .crc = 0x0ada407d, .width = 5, .height = 7 },
    .{ .png = "iVBORw0KGgoAAAANSUhEUgAAAAUAAAAHEAYAAAHnMGs7AAAAA3RFWHRhAGLcSaI7AAAAmElEQVR4nAEmAdn+ATRx0rRYfzQtANd0QPnEQ7mAAw2sxxQW2LvUje5YgKhK2l0BFIqzWTdbFhoBQz/+g+2NGEsAp9/RgzIZRZWgioEDqpENTo7gL943L+qLAKF24e2ehb1+4zmd8JTrdOWhs95/m9EqkQPgpgDH75xGYffrSXzml5ovBGChDCea502SJl4ubbyCBPsCge0I3LSi19djGJgAAACZSURBVCgta3xRkuW+VQQcWa1VfBHhBo+Ef/YRNM8qBPiOEiU2Hjrw8dEva7ybCk5v/gjz36JdSWs3B8DxtH6H5I8UzIhnFxwDlcgt+KVb0MG6PqeG7Y2MKyZ/yzMdPxszG0ZU1STscV2mihkxyMPFmwCC6yG2ZZeyy0yKs6eRkWbi51s+M4HMGzORLIlDJ/vhNzzP9qWFxPO+2JuO26PMukwAAAAASUVORK5CYII=", .crc = 0xc1e4eff2, .width = 5, .height = 7 },
};

fn unpack(text: []const u8, buf: []u8) ![]u8 {
    const decoder = std.base64.standard.Decoder;
    const out = buf[0..try decoder.calcSizeForSlice(text)];
    try decoder.decode(out, text);
    return out;
}

test "全種類の画素の形、深さ、飛び越し" {
    var buf: [8192]u8 = undefined;
    for (cases, 0..) |case, i| {
        errdefer std.debug.print("case {d}\n", .{i});
        const image = try png.decode(testing.allocator, try unpack(case.png, &buf), .{});
        defer testing.allocator.free(image.pixels);
        try testing.expectEqual(case.width, image.width);
        try testing.expectEqual(case.height, image.height);
        try testing.expectEqual(case.crc, std.hash.Crc32.hash(image.pixels));
    }
}

test "大きすぎる画像は、確保する前に断る" {
    var buf: [8192]u8 = undefined;
    const source = try unpack(cases[0].png, &buf);
    try testing.expectError(error.TooLarge, png.decode(testing.allocator, source, .{ .side = 8 }));
    try testing.expectError(error.TooLarge, png.decode(testing.allocator, source, .{ .pixels = 62 }));
}

/// 壊した後で CRC を合わせ、中身の検査まで届くようにする
fn fixCrc(data: []u8) void {
    var at: usize = 8;
    while (at + 12 <= data.len) {
        const len = std.mem.readInt(u32, data[at..][0..4], .big);
        if (len > data.len - at - 12) return;
        std.mem.writeInt(u32, data[at + 8 + len ..][0..4], std.hash.Crc32.hash(data[at + 4 ..][0 .. 4 + len]), .big);
        at += 12 + len;
    }
}

test "壊れた入力でも落ちない" {
    var buf: [8192]u8 = undefined;
    var prng: std.Random.DefaultPrng = .init(1);
    const random = prng.random();
    for (cases) |case| {
        const source = try unpack(case.png, &buf);
        for (0..source.len) |len| {
            if (png.decode(testing.allocator, source[0..len], .{})) |image| {
                testing.allocator.free(image.pixels);
                return error.TestUnexpectedResult;
            } else |_| {}
        }
        for (0..300) |_| {
            var copy: [8192]u8 = undefined;
            const broken = copy[0..source.len];
            @memcpy(broken, source);
            for (0..random.intRangeAtMost(usize, 1, 3)) |_| broken[random.uintLessThan(usize, broken.len)] = random.int(u8);
            fixCrc(broken);
            const image = png.decode(testing.allocator, broken, .{ .side = 300 }) catch continue;
            testing.allocator.free(image.pixels);
        }
    }
}

fn fuzzOne(_: void, smith: *testing.Smith) !void {
    var buf: [8192]u8 = undefined;
    const source = try unpack(cases[smith.index(cases.len)].png, &buf);
    for (0..8) |_| {
        if (smith.eos()) break;
        source[smith.index(source.len)] = smith.value(u8);
    }
    fixCrc(source);
    const image = png.decode(testing.allocator, source, .{ .side = 300 }) catch return;
    testing.allocator.free(image.pixels);
}

test "ファズ" {
    try testing.fuzz({}, fuzzOne, .{});
}
