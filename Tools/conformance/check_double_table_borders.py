#!/usr/bin/env python3
"""Compare table-border SVGs with pinned Office PNG and PDF references.

Requires resvg-py 0.5.0 and Pillow 12.3.0. The unchanged whole-image gate is
0.5 percent differing pixels at channel tolerance16. Failures remain failures.
Run vector verification separately with --pdf using PyMuPDF1.27.2.3.
"""
import argparse, hashlib, io, json, math, sys, zipfile
from importlib.metadata import PackageNotFoundError, version as metadata_version
from pathlib import Path
import xml.etree.ElementTree as ET


def extract_blue_line_vertices(svg_text_or_root):
    root = ET.fromstring(svg_text_or_root) if isinstance(svg_text_or_root, (str, bytes)) else svg_text_or_root
    actual = []
    invalid_line = False
    for line in root.iter():
        if line.tag.split('}')[-1] != 'line' or line.get('stroke') != '#0000FF':
            continue
        x, y, u, v = [float(line.get(k)) / 12700 for k in ['x1', 'y1', 'x2', 'y2']]
        half = float(line.get('stroke-width')) / 25400
        length = math.hypot(u - x, v - y)
        if length == 0:
            invalid_line = True
            continue
        dx, dy = -(v - y) / length * half, (u - x) / length * half
        actual.extend([(x + dx, y + dy), (u + dx, v + dy), (u - dx, v - dy), (x - dx, y - dy)])
    return actual, invalid_line


def evaluate_pdf_vertices(slide_number, actual, expected, invalid_line=False):
    if invalid_line or not actual or not expected:
        error = math.inf
    else:
        maximum = max(min(math.dist(p, q) for q in actual) for p in expected)
        reverse = max(min(math.dist(p, q) for q in expected) for p in actual)
        error = max(maximum, reverse)
    return {
        'slide': slide_number,
        'maxVertexErrorPt': error,
        'passed': not invalid_line and len(expected) == len(actual) == 8 and error < 0.001,
    }


def evaluate_band_bounds(slide_number, expected, actual):
    def bounds(rectangles):
        if not rectangles:
            return None
        return [min(r[0] for r in rectangles), max(r[2] for r in rectangles)] + sorted(
            set(round(v, 3) for r in rectangles for v in [r[1], r[3]])
        )
    left, right = bounds(expected), bounds(actual)
    error = max(abs(a - b) for a, b in zip(left, right)) if (left is not None and right is not None and len(left) == len(right)) else math.inf
    return {'slide': slide_number, 'maxBandBoundaryErrorPt': error, 'passed': error < 0.001}


def composite_rgb_over_white(image):
    from PIL import Image
    rgba = image.convert('RGBA')
    background = Image.new('RGBA', rgba.size, (255, 255, 255, 255))
    return Image.alpha_composite(background, rgba).convert('RGB')


def verify_png_oracle_versions():
    try:
        resvg_ver = metadata_version('resvg-py')
        pillow_ver = metadata_version('Pillow')
    except PackageNotFoundError as exc:
        raise ValueError('requires resvg-py0.5.0 and Pillow12.3.0') from exc
    if resvg_ver != '0.5.0' or pillow_ver != '12.3.0':
        raise ValueError('requires resvg-py0.5.0 and Pillow12.3.0')


def apply_style_boundary(row, probes):
    row['boundaryProbes'] = probes
    row['boundaryPassed'] = bool(probes) and max(p['maxChannelDelta'] for p in probes) <= 1
    row['passed'] = bool(row['passed']) and row['boundaryPassed']
    return row


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('svg_directory', type=Path)
    parser.add_argument('fixture_directory', type=Path)
    parser.add_argument('--styles', action='store_true')
    parser.add_argument('--rtl', action='store_true')
    parser.add_argument('--pdf', action='store_true')
    parser.add_argument('--output', type=Path, required=True)
    args = parser.parse_args()
    style_name = 'style-precedence-rtl' if args.rtl else 'style-precedence'
    manifest = json.loads((args.fixture_directory / (style_name + '.json' if args.styles else 'manifest.json')).read_text())
    source = args.fixture_directory / (style_name + '.pptx' if args.styles else 'double-borders.pptx')
    if hashlib.sha256(source.read_bytes()).hexdigest() != manifest['sha256']:
        parser.error('source hash mismatch')
    rows = []
    if args.pdf:
        try:
            import fitz
        except ImportError as exc:
            parser.error(f'requires PyMuPDF1.27.2.3 ({exc})')
        if fitz.VersionBind != '1.27.2.3':
            parser.error('requires PyMuPDF1.27.2.3')
        pdf = args.fixture_directory / 'powerpoint-16.113.3.pdf'
        if hashlib.sha256(pdf.read_bytes()).hexdigest() != manifest['pdfSHA256']:
            parser.error('PDF hash mismatch')
        with fitz.open(pdf) as doc:
            if len(doc) != 29 or any(tuple(p.rect) != (0, 0, 864, 504) for p in doc):
                parser.error('unexpected PDF geometry')
            # No joins or coalescing: each page has exactly two blue component quads.
            # Compare their actual Office vector vertices, not raster-fitted positions.
            for n in range(1, 25):
                root = ET.parse(args.svg_directory / f'Slide{n}.svg').getroot()
                actual, invalid_line = extract_blue_line_vertices(root)
                expected = set()
                for drawing in doc[n - 1].get_drawings():
                    if drawing['fill'] != (0, 0, 1):
                        continue
                    for item in drawing['items']:
                        if item[0] == 'l':
                            expected.update(tuple(p) for p in item[1:])
                        elif item[0] == 're':
                            rect = item[1]
                            expected.update([tuple(rect.tl), tuple(rect.tr), tuple(rect.br), tuple(rect.bl)])
                rows.append(evaluate_pdf_vertices(n, actual, expected, invalid_line=invalid_line))
            for n in range(25, 30):
                # Native footer components coalesce across columns in Office. Compare
                # their union bounds and all horizontal band boundaries instead of
                # requiring the renderer to use identical primitive counts.
                expected = []
                for drawing in doc[n - 1].get_drawings():
                    if not drawing['fill'] or not (335 < drawing['rect'].y0 < 341) or drawing['rect'].y1 >= 342:
                        continue
                    for item in drawing['items']:
                        if item[0] == 're':
                            expected.append(tuple(item[1]))
                actual = []
                for line in ET.parse(args.svg_directory / f'Slide{n}.svg').getroot().iter():
                    if line.tag.split('}')[-1] != 'line':
                        continue
                    x, y, u, v = [float(line.get(k)) / 12700 for k in ['x1', 'y1', 'x2', 'y2']]
                    if y != v or not 335 < y < 341:
                        continue
                    half = float(line.get('stroke-width')) / 25400
                    actual.append((x, y - half, u, y + half))
                rows.append(evaluate_band_bounds(n, expected, actual))
    else:
        try:
            verify_png_oracle_versions()
            from PIL import Image, ImageChops
            import resvg_py
        except (ValueError, ImportError) as exc:
            parser.error(str(exc))
        archive = args.fixture_directory / (style_name + '-png.zip' if args.styles else 'powerpoint-16.113.3-png.zip')
        if hashlib.sha256(archive.read_bytes()).hexdigest() != manifest['referenceZipSHA256']:
            parser.error('reference hash mismatch')
        with zipfile.ZipFile(archive) as z:
            for c in manifest['cases']:
                n = c['slide']
                name = f'Slide{n}.png'
                raw = z.read(name)
                if hashlib.sha256(raw).hexdigest() != manifest['pngSHA256'][name]:
                    parser.error('PNG hash mismatch')
                svg_bytes = (args.svg_directory / f'Slide{n}.svg').read_bytes()
                root = ET.fromstring(svg_bytes)
                root.set('width', '1200')
                root.set('height', '700')
                rendered = resvg_py.svg_to_bytes(
                    svg_string=ET.tostring(root).decode(),
                    width=1200,
                    height=700,
                    skip_system_fonts=True,
                )
                with Image.open(io.BytesIO(rendered)) as cand_img, Image.open(io.BytesIO(raw)) as ref_img:
                    candidate = composite_rgb_over_white(cand_img)
                    reference = composite_rgb_over_white(ref_img)
                    if reference.size != (1200, 700):
                        parser.error('unexpected PNG dimensions')
                    channels = ImageChops.difference(candidate, reference).split()
                    histogram = ImageChops.lighter(ImageChops.lighter(channels[0], channels[1]), channels[2]).histogram()
                    differing = sum(histogram[17:])
                    fraction = differing / 840000
                    row = {
                        'slide': n,
                        'svgSHA256': hashlib.sha256(svg_bytes).hexdigest(),
                        'differingPixels': differing,
                        'fraction': fraction,
                        'maxChannelDelta': max((i for i, count in enumerate(histogram) if count), default=0),
                        'passed': fraction <= 0.005,
                    }
                    if args.styles:
                        # Only stable interiors: native double-line component center,
                        # solid/direct center, and backgrounds four pixels either side.
                        # Full-image failures above remain failures, independently.
                        boundary = 4 - c['boundary'] if c.get('rtl') else c['boundary']
                        x, y = (100 + 250 * boundary, 250) if c['vertical'] else (300, 150 + 80 * c['boundary'])
                        center = 1 if c['region'] == 'lastRow' and c['variant'] in ['style-only', 'current-solid', 'current-none'] else 0
                        points = [(x + d, y) if c['vertical'] else (x, y + d) for d in [-4, center, 4]]
                        errors = [max(abs(a - b) for a, b in zip(candidate.getpixel(point), reference.getpixel(point))) for point in points]
                        apply_style_boundary(row, [{'point': point, 'maxChannelDelta': error} for point, error in zip(points, errors)])
                rows.append(row)
    result = {
        'mode': 'OfficePDFVectorVertices' if args.pdf else 'OfficePNGWholeImage',
        'channelTolerance': None if args.pdf else 16,
        'pixelFractionGate': None if args.pdf else 0.005,
        'passed': all(r['passed'] for r in rows),
        'cases': rows,
    }
    args.output.write_text(json.dumps(result, indent=2) + '\n')
    print(f"{sum(r['passed'] for r in rows)}/{len(rows)} passed; {args.output}")
    sys.exit(0 if result['passed'] else 1)


if __name__ == '__main__':
    main()
