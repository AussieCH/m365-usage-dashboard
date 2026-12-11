"""Gemeinsames Layout der PDF-Anleitungen (reportlab).

Wird von setup/build-anleitung.py und sharepoint/build-anleitung.py verwendet.
"""
from reportlab.lib import colors
from reportlab.lib.enums import TA_LEFT
from reportlab.lib.pagesizes import A4
from reportlab.lib.styles import ParagraphStyle
from reportlab.lib.units import mm
from reportlab.platypus import (KeepTogether, ListFlowable, ListItem, Paragraph,
                                Preformatted, SimpleDocTemplate, Spacer, Table,
                                TableStyle)

INK = colors.HexColor("#1a1a19")
MUTED = colors.HexColor("#5f5e5a")
GRID = colors.HexColor("#d9d8d0")
HEAD_BG = colors.HexColor("#f1f0eb")
CODE_BG = colors.HexColor("#f4f4f1")
ACCENT = colors.HexColor("#2a78d6")
NOTE_BG = colors.HexColor("#eef4fc")

BASE = dict(fontName="Helvetica", fontSize=9.5, leading=13.5, textColor=INK)
S = {
    "title": ParagraphStyle("title", fontName="Helvetica", fontSize=24, leading=28, textColor=INK),
    "subtitle": ParagraphStyle("subtitle", fontName="Helvetica", fontSize=10.5, leading=14, textColor=MUTED,
                               spaceAfter=10),
    "h1": ParagraphStyle("h1", fontName="Helvetica", fontSize=16, leading=20, textColor=INK,
                         spaceBefore=16, spaceAfter=8, keepWithNext=1),
    "h2": ParagraphStyle("h2", fontName="Helvetica", fontSize=12, leading=16, textColor=INK,
                         spaceBefore=10, spaceAfter=5, keepWithNext=1),
    "body": ParagraphStyle("body", spaceAfter=6, alignment=TA_LEFT, **BASE),
    "cell": ParagraphStyle("cell", fontName="Helvetica", fontSize=8.5, leading=11.5, textColor=INK),
    "cellhead": ParagraphStyle("cellhead", fontName="Helvetica", fontSize=8.5, leading=11.5, textColor=MUTED),
    "code": ParagraphStyle("code", fontName="Courier", fontSize=8, leading=10.5, textColor=INK),
    "note": ParagraphStyle("note", **BASE),
}


def c(text):
    """Inline-Code."""
    return f'<font face="Courier" size="8.5">{text}</font>'


def b(text):
    return f"<b>{text}</b>"


def p(text, style="body"):
    return Paragraph(text, S[style])


def h1(text):
    return p(text, "h1")


def h2(text):
    return p(text, "h2")


def steps(items, bullet=False):
    """Nummerierte (oder Punkt-)Liste."""
    flow = [ListItem(p(t), leftIndent=14, value=None) for t in items]
    if bullet:
        return ListFlowable(flow, bulletType="bullet", start="•", leftIndent=14, bulletFontSize=8)
    return ListFlowable(flow, bulletType="1", leftIndent=14, bulletFontName="Helvetica",
                        bulletFontSize=9.5, bulletFormat="%s.")


def code(text):
    t = Table([[Preformatted(text.strip("\n"), S["code"])]], colWidths=[None])
    t.setStyle(TableStyle([
        ("BACKGROUND", (0, 0), (-1, -1), CODE_BG),
        ("BOX", (0, 0), (-1, -1), 0.5, GRID),
        ("LEFTPADDING", (0, 0), (-1, -1), 10), ("RIGHTPADDING", (0, 0), (-1, -1), 10),
        ("TOPPADDING", (0, 0), (-1, -1), 7), ("BOTTOMPADDING", (0, 0), (-1, -1), 7),
    ]))
    return KeepTogether([t, Spacer(1, 8)])


def note(text):
    t = Table([[p(text, "note")]], colWidths=[None])
    t.setStyle(TableStyle([
        ("BACKGROUND", (0, 0), (-1, -1), NOTE_BG),
        ("LINEBEFORE", (0, 0), (0, -1), 3, ACCENT),
        ("LEFTPADDING", (0, 0), (-1, -1), 10), ("RIGHTPADDING", (0, 0), (-1, -1), 10),
        ("TOPPADDING", (0, 0), (-1, -1), 7), ("BOTTOMPADDING", (0, 0), (-1, -1), 7),
    ]))
    return KeepTogether([t, Spacer(1, 8)])


def table(rows, widths, keep=True):
    data = [[p(x, "cellhead") for x in rows[0]]] + [[p(x, "cell") for x in r] for r in rows[1:]]
    t = Table(data, colWidths=widths, repeatRows=1)
    t.setStyle(TableStyle([
        ("BACKGROUND", (0, 0), (-1, 0), HEAD_BG),
        ("GRID", (0, 0), (-1, -1), 0.5, GRID),
        ("VALIGN", (0, 0), (-1, -1), "TOP"),
        ("LEFTPADDING", (0, 0), (-1, -1), 6), ("RIGHTPADDING", (0, 0), (-1, -1), 6),
        ("TOPPADDING", (0, 0), (-1, -1), 4), ("BOTTOMPADDING", (0, 0), (-1, -1), 4),
    ]))
    # Lange Tabellen dürfen umbrechen (Kopfzeile wiederholt sich)
    return KeepTogether([t, Spacer(1, 8)]) if keep else t


def make_footer(label):
    """Fusszeile mit Dokumentname links und Seitenzahl rechts."""
    def footer(canvas, doc):
        canvas.saveState()
        w, _ = A4
        y = 14 * mm
        canvas.setStrokeColor(GRID)
        canvas.setLineWidth(0.5)
        canvas.line(doc.leftMargin, y + 4 * mm, w - doc.rightMargin, y + 4 * mm)
        canvas.setFont("Helvetica", 8)
        canvas.setFillColor(MUTED)
        canvas.drawString(doc.leftMargin, y, f"M365 Speicher-Dashboard · {label}")
        canvas.drawRightString(w - doc.rightMargin, y, f"Seite {doc.page}")
        canvas.restoreState()
    return footer


W = A4[0] - 40 * mm  # nutzbare Breite


def build(out, story, label):
    doc = SimpleDocTemplate(
        str(out), pagesize=A4,
        leftMargin=20 * mm, rightMargin=20 * mm, topMargin=18 * mm, bottomMargin=24 * mm,
        title=f"M365 Speicher-Dashboard · {label}", author="Timme Security",
    )
    footer = make_footer(label)
    doc.build(story, onFirstPage=footer, onLaterPages=footer)
    print(f"geschrieben: {out}")
