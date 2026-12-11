# The KJ logo as vector graphics, redrawn after the design PV's group sent: "KJ"
# in brackets above three laser signals that run into the three faces sitting
# on an isochron. The faces are the vector faces of KJ's own logo
# (KJ/docs/src/assets/logo.svg); everything else is drawn here.
#
#     julia make_logo.jl
#
# writes `kj_logo.svg` (the full logo), `kj_mark.svg` ("KJ" in brackets, for
# icons too small for the plot), and PNGs of both. Rasterising needs
# LibreOffice (`soffice`) and ImageMagick (`magick`) on the PATH.

using KJ

"Coordinates of the design as sent: a 1932 × 1928 pixel image."
const W, H = 1932, 1928

"The SVG element with `id` in `svg`, a `<path …/>` or a `<g …>…</g>`."
function element(svg::AbstractString, id::AbstractString)
    at = findfirst("id=\"$id\"", svg)
    # The id is an attribute of the opening tag, so its `<` is the nearest one before.
    start = findprev('<', svg, first(at))
    tag = match(r"<(\w+)", svg, start)[1]
    stop = tag == "g" ? findnext("</g>", svg, last(at)) : findnext("/>", svg, last(at))
    return svg[start:last(stop)]
end

"""
The three faces of KJ's logo: their skin and hair fills and line art, each
with its bounding box in that file's coordinates.
"""
function faces(svg::AbstractString)
    parts(ids...) = join(element.(Ref(svg), ids), "\n")
    return [
        (parts("rect1", "g20"), (247, 0, 731, 442)),
        (parts("rect1-3", "g20-5"), (0, 424, 427, 900)),
        (parts("rect1-3-6", "rect1-3-6-7", "path21", "path21-5", "g20-9"), (506, 442, 956, 900)),
    ]
end

"`content` scaled to `width` and centred on `(cx, cy)`, from its bounding `box`."
function placed(content, box, cx, cy, width)
    x0, y0, x1, y1 = box
    s = width / (x1 - x0)
    tx, ty = cx - s * (x0 + x1) / 2, cy - s * (y0 + y1) / 2
    return "<g transform=\"translate($tx,$ty) scale($s)\">\n$content\n</g>"
end

points(pts) = join(("$x,$y" for (x, y) in pts), " ")

"A filled triangle pointing from `from` to `tip`."
function arrowhead(from, tip, color; len = 60, half = 24)
    dx, dy = tip .- from
    n = hypot(dx, dy)
    ux, uy = dx / n, dy / n
    bx, by = tip[1] - len * ux, tip[2] - len * uy
    p1 = (bx - half * uy, by + half * ux)
    p2 = (bx + half * uy, by - half * ux)
    return "<polygon points=\"$(points([tip, p1, p2]))\" fill=\"$color\"/>"
end

"A signal trace: a polyline in `color` ending in an arrow."
function trace(pts, color)
    line = "<polyline points=\"$(points(pts))\" fill=\"none\" stroke=\"$color\" stroke-width=\"16\" " *
           "stroke-linejoin=\"round\" stroke-linecap=\"round\"/>"
    return line * "\n" * arrowhead(pts[end - 1], pts[end], color)
end

const BRACKET = "#2C3E50"
const KJ_BLUE = "#1F4E79"
const AXES = "#1C2833"

"The brackets around the logo: bars `bar` wide with serifs `serif` long."
function brackets(; bar = 50, serif = 245, left = 25, top = 10, bottom = 1918)
    l, r = left, W - left
    return """
    <path d="M$(l + serif),$top H$l V$bottom H$(l + serif) V$(bottom - bar) H$(l + bar) V$(top + bar) H$(l + serif) Z" fill="$BRACKET"/>
    <path d="M$(r - serif),$top H$r V$bottom H$(r - serif) V$(bottom - bar) H$(r - bar) V$(top + bar) H$(r - serif) Z" fill="$BRACKET"/>
    """
end

kj_text(; x = 965, y = 520, size = 690) =
    "<text x=\"$x\" y=\"$y\" text-anchor=\"middle\" font-family=\"Liberation Sans, Arial, Helvetica, sans-serif\" " *
    "font-weight=\"bold\" font-size=\"$size\" fill=\"$KJ_BLUE\">KJ</text>"

svg_document(content) = """
<?xml version="1.0" encoding="UTF-8"?>
<svg xmlns="http://www.w3.org/2000/svg" width="1024px" height="1024px" viewBox="0 0 $W $H">
<rect width="$W" height="$H" fill="white"/>
$content
</svg>
"""

function logo_svg(kj_logo::AbstractString)
    orange, blue, teal = "#E39A3B", "#5A82A6", "#4BB0C4"
    orange_trace = [(75, 872), (455, 872), (488, 825), (530, 925), (575, 690), (620, 1060),
                    (655, 870), (685, 820), (715, 912), (740, 870), (790, 868), (825, 832),
                    (860, 895), (905, 735), (945, 960), (985, 870), (1100, 872)]
    blue_trace = [(75, 1180), (620, 1180), (650, 1135), (690, 1220), (735, 985), (780, 1300),
                  (815, 1180), (860, 1180), (895, 1135), (940, 1230), (985, 1025), (1030, 1350),
                  (1060, 1180), (1100, 1130), (1130, 1215), (1160, 1180), (1285, 1180)]
    teal_trace = [(75, 1485), (515, 1485), (545, 1440), (585, 1530), (630, 1310), (680, 1665),
                  (715, 1490), (745, 1525), (775, 1440), (810, 1485), (880, 1485), (905, 1420),
                  (945, 1540), (980, 1485), (1120, 1485), (1155, 1440), (1195, 1530),
                  (1240, 1280), (1285, 1665), (1330, 1430), (1360, 1520), (1390, 1485), (1480, 1485)]
    axes = """
    <polyline points="335,1715 335,690" fill="none" stroke="$AXES" stroke-width="12"/>
    $(arrowhead((335, 1715), (335, 620), AXES))
    <polyline points="335,1715 1690,1715" fill="none" stroke="$AXES" stroke-width="12"/>
    $(arrowhead((335, 1715), (1755, 1715), AXES))
    """
    isochron = "<line x1=\"1085\" y1=\"665\" x2=\"1665\" y2=\"1645\" stroke=\"$AXES\" stroke-width=\"16\" " *
               "stroke-linecap=\"round\"/>"
    (woman, wbox), (boy, bbox), (curly, cbox) = faces(kj_logo)
    return svg_document(join([
        brackets(), kj_text(), axes, isochron,
        trace(orange_trace, orange), trace(blue_trace, blue), trace(teal_trace, teal),
        placed(woman, wbox, 1218, 838, 205),
        placed(boy, bbox, 1395, 1158, 185),
        placed(curly, cbox, 1570, 1468, 180),
    ], "\n"))
end

"""
"KJ" in heavier brackets, filling the square: what is left of the logo at icon
size, where the plot and the thin brackets would not show.
"""
mark_svg() = svg_document(brackets(; bar = 170, serif = 480) * "\n" * kj_text(; y = 1300, size = 1000))

"""
Render `svg` to a PNG beside it with LibreOffice, then to each of `sizes` with
ImageMagick, as 8-bit RGBA, which window icons need (`PNG32:`; ImageMagick
would otherwise pick a palette).
"""
function rasterise(svg::AbstractString, sizes)
    dir = dirname(svg)
    run(`soffice --headless --convert-to png --outdir $dir $svg`)
    png = splitext(svg)[1] * ".png"
    for n in sizes
        run(`magick $png -resize $(n)x$(n) PNG32:$(splitext(svg)[1])_$n.png`)
    end
    return png
end

function main(dir = @__DIR__)
    kj_logo = read(joinpath(pkgdir(KJ), "docs", "src", "assets", "logo.svg"), String)
    logo, mark = joinpath(dir, "kj_logo.svg"), joinpath(dir, "kj_mark.svg")
    write(logo, logo_svg(kj_logo))
    write(mark, mark_svg())
    rasterise(logo, (64, 128, 256))
    rasterise(mark, (16, 32, 48))
    return logo
end

if abspath(PROGRAM_FILE) == @__FILE__
    main()
end
