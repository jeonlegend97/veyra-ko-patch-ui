"""Static SVG diagrams used by note pages (placeholders like ::diagram-stages::)."""

def _box(cx, cy, name, lines, main=False, w=200, h=72):
    x, y = cx - w / 2, cy - h / 2
    stroke = 'var(--acc-1)' if main else 'var(--edge)'
    fill = 'rgba(255,61,139,.10)' if main else 'none'
    out = [f'<rect x="{x}" y="{y}" width="{w}" height="{h}" rx="8" fill="{fill}" stroke="{stroke}" stroke-width="{2 if main else 1.25}"/>',
           f'<text x="{x + 14}" y="{y + 26}" font-size="13" font-weight="700" fill="var(--ink)">{name}</text>']
    for i, (t, quiet) in enumerate(lines):
        out.append(f'<text x="{x + 14}" y="{y + 46 + i * 16}" font-size="11.5" fill="{"var(--mute)" if quiet else "var(--ink-2)"}">{t}</text>')
    return '\n'.join(out)

def stages():
    rowA, rowB, c1, c2, c3, W, H = 110, 240, 130, 380, 630, 200, 72
    arrows = [f'M{c1 + W/2} {rowA}H{c2 - W/2}', f'M{c2 + W/2} {rowA}H{c3 - W/2}',
              f'M{c3 - 30} {rowA + H/2}V{rowB - H/2}', f'M{c3 + 30} {rowB - H/2}V{rowA + H/2}', f'M{c3 - W/2} {rowB}H{c2 + W/2}']
    parts = [
        '<svg class="diagram" viewBox="0 0 760 300" role="img" aria-label="12/11 로그는 신고 접수와 출동 중 단계만 담고 있다">',
        '<defs><marker id="stage-arrow" viewBox="0 0 10 10" refX="9" refY="5" markerWidth="6" markerHeight="6" orient="auto-start-reverse"><path d="M0 0L10 5L0 10z" fill="var(--edge)"/></marker></defs>',
        '<text x="30" y="34" font-size="15" font-weight="700" fill="var(--ink)">12/11 로그는 신고 접수와 출동 중 단계만 담고 있다</text>',
        '<g fill="none" stroke="var(--edge)" stroke-width="1.25">' + ''.join(f'<path d="{d}" marker-end="url(#stage-arrow)"/>' for d in arrows) + '</g>',
        _box(c1, rowA, '신고 접수', [('들어온 정보: 위치', False)]),
        _box(c2, rowA, '출동 중', [('용의자 수, 인상착의, 복장,', False), ('시야(신고), 이동 수단', False)], main=True),
        _box(c3, rowA, '추격', [('로그 없음 (수집 필요)', True)]),
        _box(c3, rowB, '시야 상실', [('로그 없음 (수집 필요)', True)]),
        _box(c2, rowB, '지역 경계', [('로그 없음 (수집 필요)', True)]),
        f'<text x="{c3 - 38}" y="{(rowA + rowB) / 2 + 4}" text-anchor="end" font-size="11.5" fill="var(--mute)">놓침</text>',
        f'<text x="{c3 + 38}" y="{(rowA + rowB) / 2 + 4}" font-size="11.5" fill="var(--mute)">재발견</text>',
        '</svg>',
    ]
    return '<figure class="figure">' + '\n'.join(parts) + '<figcaption>경계 단계 5개 · 12/11 로그에 들어온 정보</figcaption></figure>'

DIAGRAMS = {'stages': stages}
