#!/bin/sh
# Convert Markdown to PDF with Japanese typesetting (LuaLaTeX + luatexja).
#   md2pdf input.md [output.pdf] [extra pandoc options...]
# Fonts: MD2PDF_CJK_FONT / MD2PDF_CJK_SANS_FONT (default: Noto Serif/Sans CJK JP)
set -eu

if [ $# -lt 1 ] || [ "$1" = "-h" ] || [ "$1" = "--help" ]; then
    echo "usage: md2pdf input.md [output.pdf] [pandoc options...]" >&2
    exit 2
fi

in=$1
shift
case ${1:-} in
    *.pdf) out=$1; shift ;;
    *)
        # Strip the extension of the file name only, not of a dotted directory.
        case ${in##*/} in
            *.*) out=${in%.*}.pdf ;;
            *) out=$in.pdf ;;
        esac ;;
esac

exec pandoc "$in" -o "$out" \
    --pdf-engine=lualatex \
    -V documentclass=ltjsarticle \
    -V CJKmainfont="${MD2PDF_CJK_FONT:-Noto Serif CJK JP}" \
    -V CJKsansfont="${MD2PDF_CJK_SANS_FONT:-Noto Sans CJK JP}" \
    -V geometry:margin=25mm \
    -V colorlinks=true \
    "$@"
