#!/usr/bin/python3 -I
# mkpdflinks.py OUT KIND: a PDF with link annotations, for «Traduci». Standard library only.
#   normale  links to the web (a word, an address cut at the line's end), to a page (by name), an email, a user name and
#            a telephone number without a link; and links that must not be written again: a script, a local file, a
#            program, another PDF, a hidden one
#   cicli    tables of names that point to themselves, destinations inside destinations, rectangles without numbers
#   tante    200,000 annotations on one page
#   quadri   an annotation with a million points
#   lunghi   2,000 links over a whole page of user names and of words without spaces (the searches in the text)
import sys
sys.dont_write_bytecode = True
sys.path.insert(0, __file__.rsplit('/', 1)[0])
from mkpdftext import PDF

SIZE, WIDE = 11, 6.6   # Courier: every letter is 0.6 of the size

def page(lines):
    out = b'BT /F1 %d Tf\n' % SIZE
    for (x, y, text) in lines:
        out += b'1 0 0 1 %d %d Tm (%s) Tj\n' % (x, y, text.encode('latin-1').replace(b'(', b'\\(').replace(b')', b'\\)'))
    return out + b'ET\n'

def rect(line, word):
    x, y, text = line
    start = x + text.index(word) * WIDE
    return b'[%.1f %.1f %.1f %.1f]' % (start, y - 3, start + len(word) * WIDE, y + 9)

def link(where, what):
    return b'<< /Type /Annot /Subtype /Link /Border [0 0 0] /Rect %s %s >>' % (where, what)

def uri(address):
    return b'/A << /S /URI /URI (%s) >>' % address

def build(out, kind):
    pdf = PDF()
    tree = pdf.reserve()
    font = pdf.add(b'<< /Type /Font /Subtype /Type1 /BaseFont /Courier /Encoding /WinAnsiEncoding >>')
    res = b'<< /Font << /F1 %d 0 R >> >>' % font
    one = [(72, 760, 'The garden in spring'),
           (72, 720, 'The photographs of the garden are on the Portfolio page of the school,'),
           (72, 706, 'and the children write about their flowers every week of the year.'),
           (72, 670, 'For the programme of the visits write to info@giardino.example or call'),
           (72, 656, '+41 21 555 01 23, and follow @giardino_verde for the news of the season.'),
           (72, 620, 'The study of the birds was published by the university last winter. See'),
           (72, 606, 'https://www.example.com/birds/of/the/garden/in/spring/and/summer-2025/'),
           (72, 592, 'chapter-3/page_12?year=2025 for the whole text and for the photographs.'),
           (72, 560, 'The script opens nothing and the folder of the teacher stays closed.')]
    two = [(72, 760, 'The second page of the garden'),
           (72, 720, 'In the autumn the leaves fall on the grass and the birds leave for the south.')]
    annots, extra, more = [], b'', []
    if kind == 'normale':
        annots = [link(rect(one[1], 'Portfolio'), uri(b'https://www.example.com/portfolio')),
                  link(rect(one[6], one[6][2]), uri(b'https://www.example.com/birds')),
                  link(rect(one[7], 'chapter-3/page_12?year=2025'), uri(b'https://www.example.com/birds')),
                  link(rect(one[3], 'programme of the visits'), b'/Dest (second)'),
                  link(rect(one[5], 'university'), b'/A << /S /GoTo /D /terzo >>'),
                  link(rect(one[8], 'script'), uri(b'javascript:app.alert\\(1\\)')),
                  link(rect(one[8], 'folder'), uri(b'file:///Users/canarino/segreto.txt')),
                  link(rect(one[8], 'teacher'), b'/A << /S /Launch /F (canarino.app) >>'),
                  link(rect(one[8], 'stays'), b'/A << /S /GoToR /F (canarinor.pdf) /D [0 /Fit] >>'),
                  link(rect(one[8], 'closed'), b'/A << /S /JavaScript /JS (canarinojs) >>'),
                  link(rect(one[8], 'opens'), b'/F 2 ' + uri(b'https://canarinonascosto.example/'))]
        extra = b'/Names << /Dests << /Kids [<< /Limits [(a) (z)] /Names [(second) [SECONDA 0 R /XYZ 72 770 0]] >>] >> >> /Dests << /terzo << /D [SECONDA 0 R /FitH 740] >> >>'
    elif kind == 'cicli':
        node = pdf.reserve()
        pdf.objects[node - 1] = b'<< /Kids [%d 0 R %d 0 R %d 0 R] /Names [(giro) (giro) (altro) %d 0 R] >>' % (node, node, node, node)
        deep = pdf.reserve()
        pdf.objects[deep - 1] = b'<< /D %d 0 R >>' % deep
        annots = [link(b'[72 720 200 730]', b'/Dest (giro)'), link(b'[72 720 200 730]', b'/Dest (altro)'), link(b'[72 720 200 730]', b'/Dest %d 0 R' % deep),
                  link(b'[72 720]', uri(b'https://www.example.com/corto')), link(b'[(a) (b) (c) (d)]', uri(b'https://www.example.com/parole')),
                  link(b'[99999999999999999999 99999999999999999999 -99999999999999999999 -9]', uri(b'https://www.example.com/enorme')), link(b'[72 720 200 730]', b'/Dest [null /XYZ null null null]'),
                  link(b'[72 720 200 730]', b'/Dest [0 /XYZ 99999999999999999999 99999999999999999999 0]'), link(b'[72 720 200 730]', b'/A %d 0 R' % deep),
                  link(rect(one[1], 'Portfolio'), uri(b'https://www.example.com/buono'))]
        extra = b'/Names << /Dests %d 0 R >>' % node
    elif kind == 'tante':
        same = pdf.add(link(rect(one[1], 'Portfolio'), uri(b'https://www.example.com/portfolio')))
        annots = [b'%d 0 R' % same] * 200000
    elif kind == 'quadri':
        points = b'[' + b'72 730 80 730 72 720 80 720 ' * 125000 + b']'
        annots = [link(rect(one[1], 'Portfolio'), uri(b'https://www.example.com/portfolio') + b' /QuadPoints ' + points)]
    elif kind == 'lunghi':
        one += [(20, 540 - 6 * k, ' '.join('@ab%03d' % (j + k) for j in range(12))) for k in range(20)]
        one += [(20, 300 - 6 * k, 'thebirdsofthegarden' * 5 + '.a' * 20 + '&' + '-a' * 20) for k in range(40)]
        more = [[(20, 760 - 12 * k, 'The birds of the garden sing in the morning, and the children listen to them by the window.') for k in range(60)]] * 6
        annots = [link(b'[0 0 612 792]', uri(b'https://www.example.com/pagina'))] * 2000
    first = pdf.reserve()
    second = pdf.reserve()
    others = [pdf.reserve() for _ in more]
    for number, lines, notes in [(first, one, annots), (second, two, [])] + [(n, lines, []) for n, lines in zip(others, more)]:
        content = pdf.stream(page(lines))
        pdf.objects[number - 1] = (b'<< /Type /Page /Parent %d 0 R /MediaBox [0 0 612 792] /Contents %d 0 R /Resources %s /Annots [%s] >>'
                                   % (tree, content, res, b' '.join(notes)))
    pdf.objects[tree - 1] = b'<< /Type /Pages /Count %d /Kids [%s] >>' % (2 + len(more), b' '.join(b'%d 0 R' % n for n in [first, second] + others))
    pdf.write(out, pdf.add(b'<< /Type /Catalog /Pages %d 0 R %s >>' % (tree, extra.replace(b'SECONDA', b'%d' % second))))

build(sys.argv[1], sys.argv[2])
