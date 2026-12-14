import Foundation

extension SimulationStudio {
    static func source(_ design: StudioDesign) throws -> String {
        let machine = try StudioMachine(design)
        let json = try JSONEncoder().encode(design)
        let payload: [String: Any] = [
            "design": try JSONSerialization.jsonObject(with: json),
            "initial": machine.initial.map { $0.instructions.map(\.encoded) },
            "advance": machine.advance.map { $0.instructions.map(\.encoded) },
            "observedField": machine.observe,
            "comparisonParameter": machine.comparison,
            "vertexShader": vertexShader,
            "fragmentShader": shader,
        ]
        let data = try JSONSerialization.data(withJSONObject: payload, options: [.sortedKeys, .withoutEscapingSlashes])
        let inline = String(decoding: data, as: UTF8.self)
            .replacingOccurrences(of: "<", with: #"\u003c"#)
            .replacingOccurrences(of: ">", with: #"\u003e"#)
            .replacingOccurrences(of: "&", with: #"\u0026"#)
            .replacingOccurrences(of: "\u{2028}", with: #"\u2028"#)
            .replacingOccurrences(of: "\u{2029}", with: #"\u2029"#)
        return "/* Validated YURA experiment specification and isolated numeric executor. */\nconst program = " + inline + ";\n" + numericJavaScript
    }

    static func preview(_ design: StudioDesign) throws -> String {
        try """
        <!doctype html>
        <html lang="ja"><head><meta charset="utf-8">
        <meta name="viewport" content="width=device-width,initial-scale=1">
        <meta http-equiv="Content-Security-Policy" content="default-src 'none'; script-src 'unsafe-inline'; style-src 'unsafe-inline'; connect-src 'none'; frame-src 'none'; worker-src 'none'; base-uri 'none'; form-action 'none'; object-src 'none'">
        <title>YURA Simulation Studio</title>
        <style>
        :root{color-scheme:dark;font:15px system-ui;color:#eee3cd;background:#151615}*{box-sizing:border-box}
        body{max-width:740px;margin:auto;padding:18px max(18px,4vw) 28px}
        h1{font-family:serif;font-size:1.8rem;font-weight:400;margin:0 0 6px;overflow-wrap:anywhere}
        p{color:#c2bcb0;line-height:1.62;margin:8px 0;overflow-wrap:anywhere}
        canvas{display:block;margin:14px auto;max-width:100%;width:min(100%,45vh);aspect-ratio:1;touch-action:none;border:1px solid #5c584b;background:#181b20}
        canvas[hidden]{display:none}
        .controls{display:flex;flex-wrap:wrap;gap:8px;margin:14px 0}
        button,input,select{font:inherit;border:1px solid #756b57;background:#22221d;color:inherit;border-radius:6px;padding:5px 8px}
        button:not(:disabled),input[type=range]{cursor:pointer}
        button:disabled{opacity:.45}
        :focus-visible{outline:2px solid #ffd69d;outline-offset:2px}
        button#run{background:#edc18c;color:#231b15}
        #fields{display:grid;grid-template-columns:repeat(auto-fit,minmax(130px,1fr));gap:10px}
        label{display:grid;gap:6px;min-width:0;overflow-wrap:anywhere}
        input{width:100%;min-width:0;accent-color:#eaba82;}
        #reading{font-variant-numeric:tabular-nums}
        #warning{color:#ffd69d}
        details{margin:15px 0;border-top:1px solid #544c40;padding-top:10px}
        summary{cursor:pointer}
        </style></head><body>
        <h1 id="title"></h1><p id="direction"></p>
        <canvas id="field" width="420" height="420" role="img" aria-label="観測場。ドラッグして局所刺激を加える"></canvas>
        <canvas id="fallback" width="420" height="420" role="img" aria-label="観測場。ドラッグして局所刺激を加える" hidden></canvas>
        <output id="reading"></output><p id="warning" role="status"></p>
        <div class="controls">
        <button type="button" id="run">実行</button><button type="button" id="pause" disabled>一時停止</button>
        <button type="button" id="step">1ステップ</button><button type="button" id="reset">初期化</button>
        <button type="button" id="stop">強制停止</button>
        </div>
        <div id="fields">
          <label>乱数シード<input id="seed" type="number" min="0" max="4294967295" step="1"></label>
          <label>触り方<select id="gesture"><option value="condition">比較条件を描く</option><option value="state">場の値を押す</option></select></label>
        </div>
        <details><summary>モデルと操作</summary>
        <p id="model"></p><p>「比較条件を描く」は、触った場所の係数を対照実験の値に近づけます。「場の値を押す」は、その場所の観測値を変えます。パラメーターまたは乱数シードを変えると初期状態に戻ります。数値実験の記録は、どちらの操作も加えずに計算した結果です。光や色は表示上の表現です。</p><p id="artist"></p><p id="renderer"></p>
        </details>
        <script>
        \(source(design))
        \(viewerJavaScript)
        </script></body></html>
        """
    }

    /// The generated formulas only produce a finite scalar field. The renderer
    /// compiles the app-owned shader and uploads a small normalized texture.
    static let shader = """
    precision mediump float;
    uniform sampler2D field;
    uniform float spacing;
    varying vec2 uv;
    void main() {
        vec2 xy = vec2(uv.x,1.0-uv.y);
        float amount = texture2D(field, xy).r;
        float dx = texture2D(field, fract(xy + vec2(spacing,0.0))).r
                 - texture2D(field, fract(xy - vec2(spacing,0.0))).r;
        float dy = texture2D(field, fract(xy + vec2(0.0,spacing))).r
                 - texture2D(field, fract(xy - vec2(0.0,spacing))).r;
        vec3 normal = normalize(vec3(-dx * 1.9, dy * 1.9, 1.0));
        float light = clamp(dot(normal, normalize(vec3(-0.42,0.53,1.0))),0.0,1.0);
        vec3 ink = mix(vec3(0.064,0.095,0.106), vec3(0.27,0.55,0.52), smoothstep(0.02,0.62,amount));
        ink = mix(ink, vec3(0.99,0.76,0.46), smoothstep(0.59,1.0,amount));
        vec2 edge = uv - vec2(0.5);
        gl_FragColor = vec4(ink * (0.45 + light * 0.70) * (1.0 - 0.60 * dot(edge,edge)), 1.0);
    }
    """

    private static let vertexShader = """
    attribute vec2 position;
    varying vec2 uv;
    void main() {
        uv = position * 0.5 + 0.5;
        gl_Position = vec4(position, 0.0, 1.0);
    }
    """

    private static let numericJavaScript = """
    function createStudio(parameters, initialSeed) {
      const { design, observedField, comparisonParameter } = program;
      const n = design.grid, count = n * n;
      const allocate = () => design.fields.map(() => new Float64Array(count));
      let state = allocate(), next = allocate(), seed = initialSeed >>> 0, step = 0;
      const stack = new Float64Array(96);
      const condition = new Float64Array(count);
      const contrast = design.comparison.value - parameters[comparisonParameter];
      function operator(op, a, b) {
        switch(op) {
          case '+': return a+b; case '-': return a-b; case '*': return a*b; case '/': return a/b; case '%': return a%b;
          case '<': return +(a<b); case '>': return +(a>b); case '<=': return +(a<=b); case '>=': return +(a>=b);
          case '==': return +(a===b); case '!=': return +(a!==b);
        }
      }
      function math(name, a, b, c) {
        switch(name) {
          case 'abs': return Math.abs(a); case 'sin': return Math.sin(a); case 'cos': return Math.cos(a);
          case 'tanh': return Math.tanh(a); case 'exp': return Math.exp(a); case 'log': return Math.log(a);
          case 'sqrt': return Math.sqrt(a); case 'floor': return Math.floor(a); case 'min': return Math.min(a,b);
          case 'max': return Math.max(a,b); case 'pow': return Math.pow(a,b);
          case 'clamp': return Math.min(Math.max(a,b),c); case 'choose': return a!==0 ? b : c;
        }
      }
      function execute(instructions, coordinates, adjacent) {
        let top = 0;
        for (const [opcode, argument, detail] of instructions) {
          let value;
          switch(opcode) {
          case 0: value=argument; break;
          case 1: value=coordinates[argument]; break;
          case 2: value=parameters[argument] + (argument===comparisonParameter ? condition[adjacent[0]]*contrast : 0); break;
          case 3: {
            const cells=state[argument];
            value = detail===5
              ? cells[adjacent[1]]+cells[adjacent[2]]+cells[adjacent[3]]+cells[adjacent[4]]-4*cells[adjacent[0]]
              : cells[adjacent[detail]];
            break;
          }
          case 4: seed=(Math.imul(seed,1664525)+1013904223)>>>0; value=seed/4294967296; break;
          case 5: value=-stack[--top]; break;
          case 6: top-=2; value=operator(argument,stack[top],stack[top+1]); break;
          case 7: top-=detail; value=math(argument,stack[top],stack[top+1],stack[top+2]); break;
          }
          if (!Number.isFinite(value) || Math.abs(value)>1e9) throw Error('計算が有限な範囲を外れました。');
          stack[top++]=value;
        }
        return stack[0];
      }
      const coordinates = [0,0,0], adjacent = [0,0,0,0,0];
      function pass(formulas) {
        coordinates[2]=step;
        for(let i=0;i<count;i++) {
          const x=i%n, y=(i-x)/n;
          coordinates[0]=2*x/(n-1)-1; coordinates[1]=2*y/(n-1)-1;
          adjacent[0]=i; adjacent[1]=y*n+(x+n-1)%n; adjacent[2]=y*n+(x+1)%n;
          adjacent[3]=((y+n-1)%n)*n+x; adjacent[4]=((y+1)%n)*n+x;
          for(let f=0;f<formulas.length;f++) next[f][i]=execute(formulas[f],coordinates,adjacent);
        }
        const old=state; state=next; next=old;
      }
      pass(program.initial);
      return {
        get observed() { return state[observedField]; },
        get step() { return step; },
        paint(cell, strength) { condition[cell]=Math.max(condition[cell],strength); },
        update() { pass(program.advance); step++; }
      };
    }
    """

    private static let viewerJavaScript = """
    (() => {
      'use strict';
      const design=program.design, n=design.grid;
      const byId=id=>document.getElementById(id);
      const field=byId('field'), fallback=byId('fallback'), reading=byId('reading'), warning=byId('warning');
      const play=byId('run'), pause=byId('pause'), step=byId('step'), seed=byId('seed'), gesture=byId('gesture');
      const set=(id,text)=>{ byId(id).textContent=text; };
      set('title',design.workTitle);
      set('direction','場をなぞって、跡に沿って何が変わるか観察する。');
      set('artist','モデルによる表現案　'+design.artDirection);
      set('model',design.model+' '+design.units+' '+design.assumptions+' '+design.limits);
      seed.value=design.seed;
      const parameters=design.parameters.map(parameter=> {
        const label=document.createElement('label'), name=document.createElement('span');
        const input=document.createElement('input'), value=document.createElement('output');
        name.textContent=parameter.label; value.textContent=parameter.value;
        input.type='range'; input.min=parameter.min; input.max=parameter.max;
        input.step='any'; input.value=parameter.value;
        input.addEventListener('input',()=>{ value.textContent=Number(input.value).toPrecision(5); });
        input.addEventListener('change',reset);
        label.append(name,input,value); byId('fields').append(label);
        return input;
      });
      function webgl() {
        const gl=field.getContext('webgl',{ alpha:false, antialias:false, depth:false, stencil:false, powerPreference:'low-power' });
        if (!gl) return null;
        function shader(type, code) {
          const shader=gl.createShader(type);
          gl.shaderSource(shader,code); gl.compileShader(shader);
          if (!gl.getShaderParameter(shader,gl.COMPILE_STATUS)) throw Error('シェーダーのコンパイルに失敗しました。');
          return shader;
        }
        const nativeProgram=gl.createProgram();
        gl.attachShader(nativeProgram,shader(gl.VERTEX_SHADER,program.vertexShader));
        gl.attachShader(nativeProgram,shader(gl.FRAGMENT_SHADER,program.fragmentShader));
        gl.linkProgram(nativeProgram);
        if (!gl.getProgramParameter(nativeProgram,gl.LINK_STATUS)) throw Error('シェーダーのリンクに失敗しました。');
        gl.useProgram(nativeProgram);
        const vertices=gl.createBuffer();
        gl.bindBuffer(gl.ARRAY_BUFFER,vertices);
        gl.bufferData(gl.ARRAY_BUFFER,new Float32Array([-1,-1,1,-1,-1,1,1,1]),gl.STATIC_DRAW);
        const position=gl.getAttribLocation(nativeProgram,'position');
        gl.enableVertexAttribArray(position); gl.vertexAttribPointer(position,2,gl.FLOAT,false,0,0);
        const texture=gl.createTexture();
        gl.activeTexture(gl.TEXTURE0); gl.bindTexture(gl.TEXTURE_2D,texture);
        gl.texParameteri(gl.TEXTURE_2D,gl.TEXTURE_WRAP_S,gl.CLAMP_TO_EDGE);
        gl.texParameteri(gl.TEXTURE_2D,gl.TEXTURE_WRAP_T,gl.CLAMP_TO_EDGE);
        gl.texParameteri(gl.TEXTURE_2D,gl.TEXTURE_MIN_FILTER,gl.LINEAR);
        gl.texParameteri(gl.TEXTURE_2D,gl.TEXTURE_MAG_FILTER,gl.LINEAR);
        gl.uniform1i(gl.getUniformLocation(nativeProgram,'field'),0);
        gl.uniform1f(gl.getUniformLocation(nativeProgram,'spacing'),1/n);
        gl.viewport(0,0,field.width,field.height);
        const image=new Uint8Array(n*n*4);
        return values=>{
          values.forEach((v,i)=>{image[4*i]=v; image[4*i+3]=255;});
          gl.texImage2D(gl.TEXTURE_2D,0,gl.RGBA,n,n,0,gl.RGBA,gl.UNSIGNED_BYTE,image);
          gl.drawArrays(gl.TRIANGLE_STRIP,0,4);
          if (gl.getError()!==gl.NO_ERROR) throw Error('WebGLの描画に失敗しました。');
        };
      }
      let surface=field, render;
      function canvas2D(message) {
        field.hidden=true; fallback.hidden=false; surface=fallback;
        set('renderer',(message ? message+' ' : '')+'Canvas 2Dで表示。');
        const ctx=fallback.getContext('2d',{ alpha:false });
        if (!ctx) throw Error('プレビューを描画できません。');
        render=values=>{
          const unit=fallback.width/n;
          values.forEach((v,i)=>{
            const t=v/255;
            ctx.fillStyle='rgb('+Math.round(18+222*t)+','+Math.round(30+162*t)+','+Math.round(35+98*t)+')';
            const x=i%n, y=Math.floor(i/n);
            ctx.fillRect(Math.floor(x*unit),Math.floor(y*unit),Math.ceil(unit),Math.ceil(unit));
          });
        };
      }
      try {
        render=webgl();
        if (!render) canvas2D('');
        else set('renderer','WebGLの照明シェーダーで表示。');
      } catch(error) { canvas2D(error.message); }
      let runtime=null, timer=null, min=0, max=1, displayMin=Infinity, displayMax=-Infinity, steps=0, start=0;
      const colors=new Uint8Array(n*n);
      function draw() {
        const values=runtime.observed;
        min=Infinity; max=-Infinity; let sum=0;
        for (const value of values) { min=Math.min(min,value); max=Math.max(max,value); sum+=value; }
        displayMin=Math.min(displayMin,min); displayMax=Math.max(displayMax,max);
        const range=Math.max(displayMax-displayMin,1e-12);
        for(let i=0;i<values.length;i++) colors[i]=displayMin===displayMax ? 100 : Math.round(255*(values[i]-displayMin)/range);
        try { render(colors); }
        catch(error) { if (surface===fallback) throw error; canvas2D(error.message); render(colors); }
        const mean=sum/values.length;
        let squares=0;
        for(const value of values) squares+=(value-mean)*(value-mean);
        reading.dataset.step=runtime.step;
        reading.dataset.mean=mean;
        reading.dataset.variance=squares/values.length;
        reading.textContent='更新 '+runtime.step+' ｜ '+design.observe+' の平均 '+mean.toPrecision(6)
          +' ｜ 範囲 '+min.toPrecision(4)+'〜'+max.toPrecision(4);
      }
      function pauseRun() {
        if (timer!==null) clearInterval(timer);
        timer=null; play.disabled=runtime===null; pause.disabled=true; step.disabled=runtime===null;
        play.textContent=runtime?.step ? '再開' : '実行';
      }
      function stop(message) {
        runtime=null; pauseRun(); warning.textContent=message;
      }
      function reset() {
        pauseRun(); warning.textContent='';
        const requested=Number(seed.value);
        try {
          if (!seed.value || !Number.isInteger(requested) || requested<0 || requested>4294967295) throw Error('シードは0〜4294967295の整数です。');
          runtime=createStudio(parameters.map(x=>Number(x.value)),requested);
          steps=0; displayMin=Infinity; displayMax=-Infinity; draw(); pauseRun();
        } catch(error) { stop(error.message); }
      }
      function tick() {
        if (!runtime) return;
        if (++steps>1200 || (timer!==null && performance.now()-start>120000)) {
          stop('プレビューの反復・時間上限に達しました。続けるには初期化してください。'); return;
        }
        try { runtime.update(); draw(); } catch(error) { stop(error.message); }
      }
      play.addEventListener('click',()=>{
        if (!runtime || timer!==null) return;
        play.disabled=true; pause.disabled=false; step.disabled=true; start=performance.now();
        timer=setInterval(tick,100);
      });
      pause.addEventListener('click',pauseRun);
      step.addEventListener('click',tick);
      byId('reset').addEventListener('click',reset);
      byId('stop').addEventListener('click',()=>stop('強制停止しました。続けるには初期化してください。'));
      seed.addEventListener('change',reset);
      document.addEventListener('visibilitychange',()=>{ if(document.hidden) pauseRun(); });
      field.addEventListener('webglcontextlost',event=>{
        event.preventDefault(); canvas2D('WebGLの描画が停止しました。');
        if(runtime) draw();
      });
      let pointer=null, lastStimulus=-Infinity;
      function stimulate(event) {
        if (!runtime || performance.now()-lastStimulus<35) return;
        const box=surface.getBoundingClientRect(), values=runtime.observed;
        const centerX=Math.floor(n*(event.clientX-box.left)/box.width);
        const centerY=Math.floor(n*(event.clientY-box.top)/box.height);
        if(centerX<0 || centerX>=n || centerY<0 || centerY>=n) return;
        lastStimulus=performance.now();
        const drawing=gesture.value==='condition';
        const strength=Math.max(1e-3,max-min,Math.max(Math.abs(min),Math.abs(max))*0.15)*0.15;
        for(let dy=-2;dy<=2;dy++) for(let dx=-2;dx<=2;dx++) {
          if(dx*dx+dy*dy>5) continue;
          const target=((centerY+dy+n)%n)*n+(centerX+dx+n)%n;
          const weight=Math.exp(-0.55*(dx*dx+dy*dy));
          if (drawing) runtime.paint(target,weight);
          else values[target]=Math.min(1e9,values[target]+strength*weight);
        }
        if (drawing && timer===null) tick();
        else draw();
      }
      for(const canvas of [field,fallback]) {
        canvas.addEventListener('pointerdown',event=>{
          if(pointer!==null) return;
          pointer=event.pointerId; canvas.setPointerCapture(pointer);
          stimulate(event);
        });
        canvas.addEventListener('pointermove',event=>{if(event.pointerId===pointer) stimulate(event);});
        for(const kind of ['pointerup','pointercancel','lostpointercapture']) {
          canvas.addEventListener(kind,event=>{if(event.pointerId===pointer) pointer=null;});
        }
      }
      reset();
    })();
    """
}
