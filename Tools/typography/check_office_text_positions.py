#!/usr/bin/env python3
"""Diagnose the pinned Office text corpus without changing its acceptance gate.

Requires the baseline checker's pinned PyMuPDF/fonttools, HarfBuzz 14.4.0,
resvg-py 0.5.0 and Pillow 12.3.0. Verifies capture/font identities, compares
declared widths or scalar positions with independent shaping and origins with the
verified PDF, then applies the unchanged native PNG gate. Optional PDF raster
and textLength ablations are diagnostics only, never candidate replacements.
No font bytes, extracted outlines or modified references are written.
Exit 0: original candidate passes; 1: original candidate fails; 2: invalid evidence.
"""
import argparse
from io import BytesIO
import hashlib
import importlib.metadata
import json
import math
from pathlib import Path
import re
import subprocess
import sys
from xml.etree import ElementTree as ET
import zipfile

from check_office_baselines import check as baselines, case_at, digest, FIXTURE, ROOT, SVG, require
sys.path.insert(0, str(ROOT / 'Tools/conformance'))
from check_text_rendering import local_fonts, prepare, TOLERANCE, MAX_DIFFERENCE_FRACTION


def span_positions(span, glyphs, scale):
    """Read emitted origins; scalar positions do not declare a final advance."""
    value = span.text or ''
    require(value and len(glyphs) == len(value), 'Expected one glyph per character')
    require(not any(name in span.attrib for name in ('y', 'dx', 'dy', 'rotate')),
            'Unsupported span positioning attribute')
    positions = [float(item) for item in re.split(r'[\s,]+', span.get('x', '').strip()) if item]
    require(positions and all(math.isfinite(position) for position in positions),
            'Missing or nonfinite span x positions')
    shaped_width = sum(glyph['ax'] for glyph in glyphs) * scale
    shaped_origins, pen = [], 0
    for glyph in glyphs:
        shaped_origins.append((pen + glyph['dx']) * scale)
        pen += glyph['ax']
    require(math.isfinite(shaped_width) and all(math.isfinite(origin) for origin in shaped_origins),
            'Nonfinite shaping result')
    width_attribute = span.get('textLength')
    if width_attribute is None:
        require(len(positions) == len(value) and 'lengthAdjust' not in span.attrib,
                'Expected one explicit x position per character without textLength')
        origins, width, mode = positions, None, 'explicitScalarPositions'
    else:
        width = float(width_attribute)
        require(len(positions) == 1 and span.get('lengthAdjust') == 'spacingAndGlyphs'
                and math.isfinite(width) and width > 0 and shaped_width > 0,
                'Unsupported legacy textLength span')
        # Legacy SVG scales both advances and glyphs to its declared textLength.
        origins = [positions[0] + origin * width / shaped_width for origin in shaped_origins]
        mode = 'textLengthSpacingAndGlyphs'
    position_span = origins[-1] - origins[0]
    shaped_span = shaped_origins[-1] - shaped_origins[0]
    return origins, {'positioning': mode, 'candidateWidthPoints': width,
                     'harfBuzzWidthPoints': shaped_width,
                     'differencePoints': None if width is None else width - shaped_width,
                     'candidatePositionSpanPoints': position_span,
                     'harfBuzzPositionSpanPoints': shaped_span,
                     'positionSpanDifferencePoints': position_span - shaped_span}


def hb_shape_command(font_path, text, *, units_per_em, kerning):
    """Build an hb-shape argv that isolates font path and text from CLI flags."""
    return [
        'hb-shape',
        f'--font-file={font_path}',
        f'--text={text}',
        '--output-format=json',
        '--no-glyph-names',
        f'--font-size={units_per_em}',
        f'--features=kern={kerning}',
    ]


def composite_rgb_over_white(image):
    """Flatten transparent rasters onto white instead of turning alpha=0 pixels black."""
    from PIL import Image
    if image.mode in ('RGBA', 'LA') or (image.mode == 'P' and 'transparency' in image.info):
        rgba = image.convert('RGBA')
        background = Image.new('RGBA', rgba.size, (255, 255, 255, 255))
        return Image.alpha_composite(background, rgba).convert('RGB')
    return image.convert('RGB')


def check(args):
    import fitz
    import resvg_py
    from PIL import Image, ImageChops
    from fontTools.ttLib import TTFont
    versions = {name: importlib.metadata.version(name) for name in ['resvg-py', 'Pillow']}
    require(versions == {'resvg-py': '0.5.0', 'Pillow': '12.3.0'}, 'Pinned raster dependencies required')
    hb = subprocess.check_output(['hb-shape', '--version'], text=True).splitlines()[0]
    require(hb == 'hb-shape (HarfBuzz) 14.4.0', 'Pinned shaping executable required')
    baseline = baselines(args)  # verifies all 268 PDF glyph outlines and source identity
    fonts = local_fonts(args.fonts)
    units = {key: TTFont(value['path'])['head'].unitsPerEm for key, value in fonts.items()}
    capture = json.loads((FIXTURE / 'manifest.json').read_text())
    source = json.loads((FIXTURE / capture['sourceManifest']).resolve().read_text())
    archive_path = FIXTURE / 'powerpoint-16.113.3-png.zip'
    require(digest(archive_path) == capture['files'][archive_path.name], 'PNG archive identity mismatch')
    reference_lines = {}
    for line in baseline['lines']:
        reference_lines.setdefault(line['case'], []).append(line)
    spans, origins, rasters = [], [], []
    document = fitz.open(FIXTURE / 'text-baseline-v1-office.pdf')
    with zipfile.ZipFile(archive_path) as archive:
        for slide in source['slides']:
            number = slide['slideIndex']
            path = args.candidates / f'slide-{number:02}.svg'
            svg = path.read_text()
            _, _, _, aliases = prepare(svg, fonts, 1200, 700)
            occurrence = {}
            for text in ET.fromstring(svg).iter(SVG + 'text'):
                match = re.fullmatch(r'translate\(([^,]+),([^\)]+)\) scale\(12700\)', text.get('transform', ''))
                require(match, 'Unsupported text transform')
                x, y = [float(value) / 12700 for value in match.groups()]
                case = case_at(slide['cases'], x, y)['id']
                index = occurrence.get(case, 0)
                occurrence[case] = index + 1
                reference = reference_lines[case][index]
                expected = [(char, origin) for span in reference['officeSpans']
                            for char, origin in zip(span['text'], span['glyphOrigins'])]
                actual = []
                for span in text:
                    value = span.text or ''
                    alias = span.get('font-family', '').split(',')[0].strip(" '\"")
                    record = aliases[alias]
                    size = float(span.get('font-size'))
                    require(float(span.get('letter-spacing', '0')) == 0, 'This corpus has no tracking')
                    scale = size / units[record['sha256']]
                    command = hb_shape_command(
                        record['path'],
                        value,
                        units_per_em=units[record['sha256']],
                        kerning='0' if span.get('kerning') == '0' else '1',
                    )
                    glyphs = json.loads(subprocess.check_output(command, text=True))
                    require(len(glyphs) == len(value) and [g['cl'] for g in glyphs] == list(range(len(value))),
                            'Expected the pinned one-glyph-per-ASCII-character profile')
                    local_origins, measurement = span_positions(span, glyphs, scale)
                    spans.append({'case': case, 'line': index, 'text': value, 'fontSHA256': record['sha256'],
                                  **measurement})
                    for char, glyph, origin in zip(value, glyphs, local_origins):
                        actual.append((char, (x + origin, y - glyph['dy'] * scale)))
                require([char for char, _ in expected] == [char for char, _ in actual], 'Glyph text mismatch')
                for ordinal, ((char, origin), (_, measured)) in enumerate(zip(expected, actual)):
                    origins.append({'case': case, 'line': index, 'characterIndex': ordinal, 'text': char,
                                    'officeOriginPoints': origin, 'candidateOriginPoints': measured,
                                    'differenceXPoints': measured[0] - origin[0]})
            for width, height in [(1200, 700), (2400, 1400)]:
                name = f'{width}x{height}/Slide{number}.png'
                data = archive.read(name)
                expected_hash = next(member['sha256'] for member in capture['pngMembers'] if member['file'] == name)
                require(hashlib.sha256(data).hexdigest() == expected_hash, 'PNG member identity mismatch')
                with Image.open(BytesIO(data)) as ref_img:
                    reference = composite_rgb_over_white(ref_img)
                require(reference.size == (width, height), 'Reference dimensions changed')
                _, _, corrected, aliases = prepare(svg, fonts, width, height)
                options = dict(width=width, height=height, skip_system_fonts=True,
                               font_files=sorted({record['path'] for record in aliases.values()}))
                def compare(candidate):
                    require(candidate.size == reference.size, 'Raster dimensions changed')
                    difference = ImageChops.difference(composite_rgb_over_white(candidate), reference)
                    changed = sum(max(pixel) > TOLERANCE for pixel in difference.get_flattened_data())
                    return {'differingPixels': changed, 'fraction': changed / (width * height),
                            'passed': changed / (width * height) <= MAX_DIFFERENCE_FRACTION}
                with Image.open(BytesIO(resvg_py.svg_to_bytes(svg_string=corrected, **options))) as raster:
                    candidate_result = compare(raster)
                entry = {'slide': number, 'width': width, 'height': height, 'svgSHA256': digest(path),
                         'referenceSHA256': expected_hash, 'candidate': candidate_result}
                if args.ablations:
                    root = ET.fromstring(corrected)
                    for span in root.iter(SVG + 'tspan'):
                        span.attrib.pop('textLength', None)
                        span.attrib.pop('lengthAdjust', None)
                    with Image.open(BytesIO(resvg_py.svg_to_bytes(
                        svg_string=ET.tostring(root, encoding='unicode'), **options))) as ablated:
                        entry['withoutTextLengthDiagnostic'] = compare(ablated)
                    pixmap = document[number - 1].get_pixmap(matrix=fitz.Matrix(width / 864, height / 504), alpha=False)
                    entry['officePDFRasterDiagnostic'] = compare(Image.frombytes('RGB', (pixmap.width, pixmap.height), pixmap.samples))
                rasters.append(entry)
    require(len(origins) == 268, 'Glyph coverage changed')
    return {'scope': 'Horizontal measurement and native PNG acceptance; ablations never replace the original candidate.',
            'tools': dict(baseline['tools'], **versions, HarfBuzz=hb), 'checkerSHA256': digest(Path(__file__)),
            'baselineCheckerSHA256': baseline['checkerSHA256'], 'captureManifestSHA256': digest(FIXTURE / 'manifest.json'),
            'pdfSHA256': baseline['pdfSHA256'], 'pptxSHA256': baseline['pptxSHA256'],
            'candidateSVGs': baseline['candidateSVGs'], 'fontHashes': sorted(fonts),
            'verifiedGlyphOutlines': 268, 'caseCount': 30, 'lineCount': 46,
            'baselinePassed': baseline['passed'], 'baselineTolerancePoints': baseline['baselineTolerancePoints'],
            'maximumBaselineDifferencePoints': baseline['maximumBaselineDifferencePoints'],
            'spanWidthScope': 'Only legacy textLength spans declare a complete width. Explicit scalar positions '
                              'measure first-to-last origins, excluding the final glyph advance.',
            'maximumSpanWidthDifferencePoints': max((abs(span['differencePoints']) for span in spans
                                                     if span['differencePoints'] is not None), default=None),
            'maximumPositionSpanDifferencePoints': max(abs(span['positionSpanDifferencePoints']) for span in spans),
            'maximumGlyphOriginXDifferencePoints': max(abs(origin['differenceXPoints']) for origin in origins),
            'channelTolerance': TOLERANCE, 'maximumDifferenceFraction': MAX_DIFFERENCE_FRACTION,
            'passed': baseline['passed'] and all(entry['candidate']['passed'] for entry in rasters),
            'rasterComparisons': rasters, 'spanMeasurements': spans, 'glyphOrigins': origins}


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('--fonts', type=Path, required=True)
    parser.add_argument('--candidates', type=Path, required=True)
    parser.add_argument('--output', type=Path, required=True)
    parser.add_argument('--ablations', action='store_true')
    args = parser.parse_args()
    try:
        report = check(args)
        args.output.parent.mkdir(parents=True, exist_ok=True)
        args.output.write_text(json.dumps(report, indent=2) + '\n')
        print(json.dumps({key: value for key, value in report.items()
                          if key not in ['spanMeasurements', 'glyphOrigins']}, indent=2))
        return 0 if report['passed'] else 1
    except (ValueError, KeyError, TypeError, OSError, ImportError, subprocess.CalledProcessError) as error:
        print('Office text positions check refused: ' + str(error), file=sys.stderr)
        return 2


if __name__ == '__main__':
    sys.exit(main())
