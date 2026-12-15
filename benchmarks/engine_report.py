#!/usr/bin/env python3
"""Render engine_compare.py results as a standalone HTML page.

    python3 -B benchmarks/engine_report.py speedometer.json > speedometer.html
"""
from html import escape
import json
from pathlib import Path
from statistics import median
import sys


LABELS = {
    'chrome': 'Chrome',
    'browse': 'Browse',
    'preview': 'Browse · WebKit preview',
    'baseline': 'Browse · before',
    'webkit': 'Plain WKWebView',
}

STYLE = """
:root{color-scheme:light dark;--paper:#faf9f6;--ink:#182a26;--muted:#55635f;--line:#d6dcd9;
      --bar:#dfe6e3;--highlight:#b4e4d3;--gain:#086144;--loss:#9b431e}
@media(prefers-color-scheme:dark){
  :root{--paper:#141918;--ink:#f4f7f6;--muted:#b5c1bd;--line:#37413e;--bar:#343f3c;
        --highlight:#195945;--gain:#85e3be;--loss:#ffb590}
}
body{background:var(--paper);color:var(--ink);margin:auto;padding:4vh 4vw;max-width:1100px;
     font:15px/1.5 system-ui;font-variant-numeric:tabular-nums}
header{display:flex;justify-content:space-between;flex-wrap:wrap;border-bottom:1px solid var(--line);
       padding-bottom:12px;font-size:14px}
h1{font-size:clamp(32px,5vw,48px);letter-spacing:-.045em;margin:24px 0 0}
h2{margin:32px 0 0;letter-spacing:-.02em}
p,small{color:var(--muted);margin:4px 0 14px}
section{overflow-x:auto}
table{width:100%;border-spacing:0;font-size:14px;white-space:nowrap}
th,td{border-bottom:1px solid var(--line);text-align:right;padding:8px}
th:first-child{text-align:left;padding-left:0}
tbody th{font-weight:500}
tbody tr:hover{background:var(--bar)}
td.score{background:linear-gradient(to right,var(--bar) var(--width),transparent 0);
         min-width:110px;width:23%;font-size:19px;font-weight:700}
tr.browse td.score{--bar:var(--highlight)}
small{display:block;margin:0;font-size:12px}
.gain{color:var(--gain)}.loss{color:var(--loss)}
.runs span{display:inline-block;margin-left:14px}
.runs{white-space:normal}
footer{margin:16px 0;color:var(--muted);font-size:13px}
"""


def report(data):
    trials = data['trials']
    if not trials or not all(t.get('valid') and t['suites'] == 20 and t['engine'] in LABELS
                             and len(t['metrics']['Score']['values']) == 10 for t in trials):
        raise ValueError('Expected complete, valid Speedometer 3.1 trials')
    engines = [e for e in LABELS if any(t['engine'] == e for t in trials)]
    runs = {e: [t for t in trials if t['engine'] == e] for e in engines}
    suites = [name for name in trials[0]['metrics'] if '/' not in name
              and not name.startswith('Iteration-') and name not in ('Score', 'Geomean')]
    if len(suites) != 20:
        raise ValueError('Expected 20 suite timings')

    def medians(key):
        return {e: median(t['metrics'][key]['mean'] for t in runs[e]) for e in engines}

    def gap(values, engine, higher):
        if engine == 'chrome':
            return '—'
        difference = round(100 * (values[engine] / values['chrome'] - 1), 1)
        if not difference:
            return '0.0%'
        color = 'gain' if (difference > 0) == higher else 'loss'
        return f'<span class="{color}">{difference:+.1f}%</span>'

    hardware = data['hardware']
    versions = dict(data['versions'])
    versions['webkit'] = hardware['webkit']
    versions['preview'] = f"WebKit {data.get('preview_webkit')}"
    scores = medians('Score')
    comparison = '<th>vs Chrome</th>' if 'chrome' in engines else ''
    rows = []
    for e in engines:
        width = 100 * scores[e] / max(scores.values())
        individual = ' '.join(
            f'<span>R{int(t["round"])} &nbsp; {t["score"]:.1f} {escape(t["confidence"])}</span>'
            for t in runs[e])
        delta = f'<td>{gap(scores, e, True)}</td>' if comparison else ''
        rows.append(f'<tr class="{e}"><th scope="row">{LABELS[e]}<small>{escape(str(versions[e]))}</small></th>'
                    f'<td class="score" style="--width:{width:.2f}%">{scores[e]:.1f}</td>'
                    f'{delta}<td class="runs">{individual}</td></tr>')

    columns = ''.join(f'<th scope="col">{LABELS[e]}</th>' for e in engines)
    explanation = 'A positive percentage means more time than Chrome.' if comparison else ''
    timings = []
    for suite in suites:
        times = medians(suite)
        cells = []
        for e in engines:
            delta = f' &nbsp; {gap(times, e, False)}' if comparison and e in ('browse', 'preview') else ''
            cells.append(f'<td>{times[e]:.2f}{delta}</td>')
        timings.append(f'<tr><th scope="row">{escape(suite)}</th>{"".join(cells)}</tr>')
    return f"""<!doctype html>
<html lang="en"><head><meta charset="utf-8">
<meta name="viewport" content="width=device-width,initial-scale=1">
<title>Speedometer 3.1 · Browse performance lab</title><style>{STYLE}</style></head>
<body><header><strong>Browse &nbsp; / &nbsp; Performance lab</strong>
<span>{escape(hardware['gpu'] or 'Mac')} · macOS {escape(data['macOS'])}</span></header>
<main><h1>Speedometer 3.1</h1>
<p>Higher scores are better. Each ± range comes from one run of 10 iterations.</p>
<section aria-label="Scores" tabindex="0"><table aria-label="Scores by browser">
<thead><tr><th>Browser</th><th>Median score</th>{comparison}<th>Individual runs</th></tr></thead>
<tbody>{''.join(rows)}</tbody></table></section>
<h2>Time by suite</h2>
<p>Lower times are better. Values are in milliseconds. {explanation}</p>
<section aria-label="Suite timings" tabindex="0"><table aria-label="Median suite times in milliseconds">
<thead><tr><th>Suite</th>{columns}</tr></thead><tbody>{''.join(timings)}</tbody></table></section></main>
<footer>Medians use the unrounded means from each run. System WebKit {escape(hardware['webkit'])}.</footer>
</body></html>"""


if __name__ == '__main__':
    if len(sys.argv) != 2:
        sys.exit(__doc__)
    print(report(json.loads(Path(sys.argv[1]).read_text())))
