import Foundation

enum ResearchPreset: String, Codable, CaseIterable, Sendable {
    case cellular, rotation, sandpile, logistic, folds

    static var discoverable: [Self] { allCases.filter { $0 != .folds } }

    var label: String {
        switch self {
        case .cellular: "セル・オートマトン"
        case .rotation: "回転の同期"
        case .sandpile: "砂山の雪崩"
        case .logistic: "周期倍化"
        case .folds: "二枚の折り跡"
        }
    }

    var area: String {
        switch self {
        case .cellular: "計算と情報"
        case .rotation: "同期と時間"
        case .sandpile: "集団現象と構造"
        case .logistic: "非線形力学"
        case .folds: "履歴と材料"
        }
    }

    var law: String {
        switch self {
        case .cellular: "セルの左右と中央の3ビットを0〜7へ変換し、ルール番号の該当ビットを次世代にする。幅95、周期境界。"
        case .rotation: "x ← x + ω − k sin(2πx)/(2π)。円周上の位置は x mod 1、回転数の推定は展開した x の増分で測る。"
        case .sandpile: "セルが4粒に達したら上下左右に1粒ずつ分配する。境界の外へ出た粒を数える。"
        case .logistic: "x ← r x (1 − x)。初期値0.2。後半のテンプレートとの差や標準偏差は有限回の計算結果。"
        case .folds: "3つの独立素子はAが20/60、Bが40/50、Cが60/90（解除/反転）。しきい値間では状態を保持する。"
        }
    }
}

struct ResearchExperiment: Codable, Equatable, Sendable {
    let preset: ResearchPreset
    let seed: String
    let parameters: [String: String]
    let observations: [String]
    let check: String
    let iterations: Int

    var markdown: String {
        """
        ## 数値実験
        - 使用モデル　\(preset.label)
        - 更新則　\(preset.law)
        - 初期条件　\(seed)
        - 条件　\(parameters.sorted { $0.key < $1.key }.map { "\($0.key)=\($0.value)" }.joined(separator: "、"))
        - 実行上限　\(iterations) 回または更新

        \(observations.map { "- \($0)" }.joined(separator: "\n"))

        ### 照合
        \(check)

        順序の比較、有限回の測定、またはモデル内の照合です。実物での再現や一般的な定理の証明は別の検証を必要とします。
        """
    }
}

enum ResearchStudio {
    enum Failure: LocalizedError {
        case limit, mismatch
        var errorDescription: String? {
            switch self {
            case .limit: "実験の反復上限に達しました。"
            case .mismatch: "検証条件を満たしませんでした。結果の確定を見送りました。"
            }
        }
    }

    static func run(_ preset: ResearchPreset) throws -> ResearchExperiment {
        try Task.checkCancellation()
        switch preset {
        case .cellular: return try cellular()
        case .rotation: return try rotation()
        case .sandpile: return try sandpile()
        case .logistic: return try logistic()
        case .folds:
            return .init(preset: preset, seed: "甲 0→55→46、乙 0→80→35→46",
                         parameters: ["試し押し": "55 と 60"],
                         observations: ["55では甲010、乙110。60では両方110。"],
                         check: "Research 001の保存済み数値実験。アーカイブに再現コードを保存。", iterations: 8)
        }
    }

    private static func cellular() throws -> ResearchExperiment {
        func evolve(rule: Int) throws -> (ones: Int, fingerprint: Int) {
            var cells = Array(repeating: 0, count: 95)
            cells[47] = 1
            for _ in 0..<48 {
                try Task.checkCancellation()
                let current = cells
                for i in cells.indices {
                    let index = 4 * current[(i + 94) % 95] + 2 * current[i] + current[(i + 1) % 95]
                    cells[i] = (rule >> index) & 1
                }
            }
            return (cells.reduce(0, +), cells.enumerated().reduce(0) { $0 + ($1.offset + 1) * $1.element })
        }
        let a = try evolve(rule: 30)
        let b = try evolve(rule: 90)
        let repeated = try evolve(rule: 90)
        guard (b.ones, b.fingerprint) == (4, 192), (b.ones, b.fingerprint) == (repeated.ones, repeated.fingerprint),
              a.fingerprint != b.fingerprint else { throw Failure.mismatch }
        return .init(preset: .cellular, seed: "中央1セルだけON、乱数なし",
                     parameters: ["幅": "95", "世代": "48", "規則": "30 / 90"],
                     observations: ["第48世代のON数　規則30は\(a.ones)、規則90は\(b.ones)。",
                                    "位置で重み付けした和　規則30は\(a.fingerprint)、規則90は\(b.fingerprint)。"],
                     check: "規則90を再実行して一致。48=32+16 から得られる±16と±48を周期境界に折り返した4点の位置和とも照合。", iterations: 13_680)
    }

    private static func rotation() throws -> ResearchExperiment {
        func rate(_ omega: Double, _ k: Double) throws -> Double {
            var x = 0.17
            var start = x
            for i in 0..<1_600 {
                if i.isMultiple(of: 64) { try Task.checkCancellation() }
                if i == 400 { start = x }
                x += omega - k * sin(2 * .pi * x) / (2 * .pi)
            }
            return (x - start) / 1_200
        }
        let control = try rate(0.1, 0)
        let slower = try rate(0.1, 0.9)
        let faster = try rate(0.27, 0.9)
        guard abs(control - 0.1) < 1e-9, abs(slower) < 1e-6, faster > 0.1 else { throw Failure.mismatch }
        return .init(preset: .rotation, seed: "x = 0.17、乱数なし",
                     parameters: ["ω": "0.10 / 0.27", "k": "0 / 0.9", "過渡": "400"],
                     observations: ["非結合対照の回転数 \(control.formatted(.number.precision(.fractionLength(4))))。",
                                    "結合0.9の回転数　ω0.10は\(slower.formatted(.number.precision(.fractionLength(4))))、ω0.27は\(faster.formatted(.number.precision(.fractionLength(4))))。"],
                     check: "k=0の対照が解析値ωに一致。同一結合で停止に近い条件と回転する条件を分けられた。", iterations: 4_800)
    }

    private static func sandpile() throws -> ResearchExperiment {
        let width = 27
        let grains = 800
        func relax(reverse: Bool) throws -> (field: [Int], lost: Int, moves: Int) {
            var grid = Array(repeating: 0, count: width * width)
            grid[grid.count / 2] = grains
            var lost = 0
            var moves = 0
            let order = reverse ? Array(grid.indices.reversed()) : Array(grid.indices)
            for _ in 0..<2_000 {
                try Task.checkCancellation()
                var changed = false
                for i in order where grid[i] >= 4 {
                    let batch = grid[i] / 4
                    grid[i] -= 4 * batch
                    moves += batch
                    changed = true
                    let x = i % width, y = i / width
                    for (dx, dy) in [(1, 0), (-1, 0), (0, 1), (0, -1)] {
                        if (0..<width).contains(x + dx), (0..<width).contains(y + dy) {
                            grid[(y + dy) * width + x + dx] += batch
                        } else { lost += batch }
                    }
                    guard moves <= 60_000 else { throw Failure.limit }
                }
                if !changed { return (grid, lost, moves) }
            }
            throw Failure.limit
        }
        let first = try relax(reverse: false), other = try relax(reverse: true)
        guard first.field == other.field, first.lost == other.lost,
              first.field.reduce(0, +) + first.lost == grains else { throw Failure.mismatch }
        return .init(preset: .sandpile, seed: "盤面全体は空、中心に800粒、乱数なし",
                     parameters: ["幅": "\(width)", "開境界": "盤外へ流出", "転倒閾値": "4"],
                     observations: ["安定後の粒数 \(grains - first.lost)、境界へ \(first.lost)、転倒 \(first.moves)。"],
                     check: "走査順を反転しても全セルの最終値が一致。残留粒と流出粒の和は初期粒数に一致。", iterations: 120_000)
    }

    private static func logistic() throws -> ResearchExperiment {
        func estimate(_ r: Double) throws -> Int {
            var x = 0.2
            var tail = Set<Int>()
            for i in 0..<1_200 {
                if i.isMultiple(of: 64) { try Task.checkCancellation() }
                x = r * x * (1 - x)
                if i >= 1_100 { tail.insert(Int((x * 1_000_000).rounded())) }
            }
            guard (0...1).contains(x) else { throw Failure.mismatch }
            return tail.count
        }
        let counts = try [2.9, 3.2, 3.5].map(estimate)
        guard counts == [1, 2, 4] else { throw Failure.mismatch }
        return .init(preset: .logistic, seed: "x = 0.2、乱数なし",
                     parameters: ["r": "2.9 / 3.2 / 3.5", "丸め": "10⁻⁶", "末尾": "100点"],
                     observations: ["丸めた末尾の異なる値の数が、rの順に \(counts.map(String.init).joined(separator: " → "))。"],
                     check: "同じ更新則、初期値、測定窓で3条件を比較し、丸め後の値の数を照合。", iterations: 3_600)
    }

    static func html(_ preset: ResearchPreset) -> String {
        """
        <!doctype html>
        <html lang="ja"><meta charset="utf-8">
        <meta name="viewport" content="width=device-width,initial-scale=1">
        <meta http-equiv="Content-Security-Policy" content="default-src 'none'; script-src 'unsafe-inline'; style-src 'unsafe-inline'; connect-src 'none'; base-uri 'none'; form-action 'none'; object-src 'none'">
        <title>\(preset.label) — YURA Research Lab</title>
        <style>
        :root{color-scheme:dark}*{box-sizing:border-box}body{margin:auto;max-width:840px;padding:24px;color:#f4e6cf;background:#171c1a;font:15px system-ui}
        h1{font-family:serif;font-weight:400}p{color:#cbbfae;line-height:1.6}canvas{width:100%;max-height:60vh;object-fit:contain;border:1px solid #6a5b48;background:#131a18}
        .controls{display:flex;gap:14px;align-items:center;flex-wrap:wrap;padding-top:15px}input{accent-color:#e4ad70;flex:1;min-width:105px}
        button{background:#2a3029;color:inherit;border:1px solid #a17b53;padding:8px 16px}button:focus-visible,input:focus-visible{outline:2px solid #f2ba72}
        </style>
        <h1>\(preset.label)</h1><p id="instruction">\(preset.law)</p>
        <canvas id="field" width="720" height="360" role="img" aria-label="計算結果を色で表示"></canvas>
        <div class="controls"><label for="parameter" id="label">調整</label><input id="parameter" type="range"><output id="number" for="parameter"></output><button id="reset">初期状態</button></div>
        <p id="result" aria-live="polite"></p><p>色、広がり方、明るさは表示上の表現です。計算は固定上限内で実行します。</p>
        <script>
        (() => {
          'use strict';
          const kind = '\(preset.rawValue)';
          const configurations = {
            cellular: [0, 255, 30, '規則番号'], rotation: [0, 50, 10, '駆動 ω × 100'],
            sandpile: [80, 1200, 800, '中心の粒数'], logistic: [275, 400, 350, 'r × 100'],
            folds: [0, 100, 46, '押し加減']
          };
          const [min, max, initial, label] = configurations[kind];
          const field = document.querySelector('#field'), ctx = field.getContext('2d', { alpha: false });
          const selector = document.querySelector('#parameter'), result = document.querySelector('#result');
          const output = document.querySelector('#number');
          const w = field.width, h = field.height;
          let folds, frame = 0;
          Object.assign(selector, { min, max, step: 1, value: initial });
          document.querySelector('#label').textContent = label;
          function square(x, y, side, color) { ctx.fillStyle = color; ctx.fillRect(x, y, side, side); }
          function cellular(rule) {
            let line = new Uint8Array(95); line[47] = 1;
            for (let step = 0; step < 48; step++) {
              for (let x = 0; x < line.length; x++) if (line[x]) square(26 + x * 7, 10 + step * 7, 6, '#e9b77d');
              line = line.map((bit, i, old) => (rule >> (4 * old[(i + 94) % 95] + 2 * bit + old[(i + 1) % 95])) & 1);
            }
            return '48回更新。最終世代のON数 ' + line.reduce((n, bit) => n + bit, 0);
          }
          function rotation(value) {
            let x = .17, start = x;
            for (let i = 0; i < 1600; i++) {
              if (i === 400) start = x;
              x += value / 100 - .9 * Math.sin(2 * Math.PI * x) / (2 * Math.PI);
              if (i >= 400) square(i % 680 + 20, (1 - (x - Math.floor(x))) * 308 + 21, 2, '#bad4a9');
            }
            return '回転数の推定 ' + ((x - start) / 1200).toFixed(4);
          }
          function sandpile(value) {
            const grid = new Uint16Array(729), neighbors = [[-1,0],[1,0],[0,-1],[0,1]];
            grid[364] = value;
            let lost = 0, stable = false;
            for (let pass = 0; pass < 2000; pass++) {
              stable = true;
              for (let i = 0; i < grid.length; i++) {
                if (grid[i] < 4) continue;
                stable = false;
                const batch = Math.floor(grid[i] / 4); grid[i] -= 4 * batch;
                for (const [dx,dy] of neighbors) {
                  const nx = i % 27 + dx, ny = Math.floor(i / 27) + dy;
                  if (nx < 0 || nx > 26 || ny < 0 || ny > 26) lost += batch;
                  else grid[ny * 27 + nx] += batch;
                }
              }
              if (stable) break;
            }
            const colors = ['#1b2723','#6f8561','#d6ac70','#f7d3a2'];
            grid.forEach((n,i) => square(199 + i % 27 * 12, 18 + Math.floor(i / 27) * 12, 11, colors[Math.min(n, 3)]));
            return stable ? '盤面 ' + (value - lost) + ' 粒、流出 ' + lost + ' 粒' : '反復上限に到達';
          }
          function logistic(value) {
            const r = value / 100, last = new Set(); let x = .2;
            for (let i = 0; i < 1200; i++) {
              x = r * x * (1 - x);
              if (i >= 1100) last.add(Math.round(x * 1000000));
              if (i >= 560) square(i - 525, 20 + (1 - x) * 314, 3, '#e9b77d');
            }
            return 'r = ' + r.toFixed(2) + '。末尾100点の異なる値（丸め後） ' + last.size;
          }
          function foldView(value) {
            const limits = [[20,60],[40,50],[60,90]];
            folds.forEach((sheet, index) => {
              const before = sheet.join('');
              limits.forEach(([off,on], i) => sheet[i] = value >= on ? 1 : value <= off ? 0 : sheet[i]);
              const count = sheet.reduce((sum, bit) => sum + bit, 0);
              const x = 180 + 360 * index, y = 166 + value / 9;
              ctx.fillStyle = '#f0dfb8';
              ctx.beginPath(); ctx.moveTo(x - 105,y - 82); ctx.lineTo(x + 104,y - 78);
              ctx.lineTo(x + 95,y + 67); ctx.lineTo(x - 96,y + 72); ctx.closePath(); ctx.fill();
              for (let j = 0; j < count; j++) {
                ctx.fillStyle = j % 2 ? '#a08d67' : '#baaa82';
                ctx.beginPath(); ctx.moveTo(x - 98, y + j * 19);
                ctx.lineTo(x + 97,y - 61 + j * 31); ctx.lineTo(x + 62,y + 45); ctx.closePath(); ctx.fill();
              }
              if (before !== sheet.join('')) square(x - 2, y + 91, 4, '#e7ad73');
            });
            return '折れ数　甲 ' + folds[0].reduce((a,b) => a+b,0) + ' ／ 乙 ' + folds[1].reduce((a,b) => a+b,0);
          }
          const draw = { cellular, rotation, sandpile, logistic, folds: foldView }[kind];
          function render(value) {
            output.textContent = String(value);
            ctx.fillStyle = '#131b18'; ctx.fillRect(0, 0, w, h);
            result.textContent = draw(value);
          }
          selector.addEventListener('input', () => {
            // History uses every input event. Other views can coalesce independent redraws.
            if (kind === 'folds') render(selector.valueAsNumber);
            else {
              cancelAnimationFrame(frame);
              frame = requestAnimationFrame(() => render(selector.valueAsNumber));
            }
          });
          function reset() {
            cancelAnimationFrame(frame);
            folds = [[0,1,0],[1,0,0]];
            selector.value = initial;
            render(initial);
          }
          document.querySelector('#reset').addEventListener('click', reset);
          reset();
        })();
        </script></html>
        """
    }
}
