import AppKit
import MetalKit

/// The avatar's looks: how each mood holds itself and how each feeling changes its face and colour.
enum AvatarLook {
    typealias P = [String: Double]
    // eo/ew eye height/width, lt upper lid, la lid slant (+ worried, - determined), cr smiling eyes, gx/gy gaze, ti tilt, sc size,
    // en light, sp speed, wv strands loose..ordered, re how far they reach, ri ripple, fl fade in and out, ha halo, pu slow ring,
    // as one eye bigger, sq squash, br breathing, look how much it follows the pointer, lp holds a laptop (Buddy)
    static let base: P = ["eo":0.95,"ew":1,"lt":0,"la":0,"cr":0,"gx":0,"gy":0,"ti":0,"sc":1,"en":0.6,"sp":0.6,"wv":0.4,"re":0.80,"ri":0,"fl":0,"ha":0.6,"pu":0,"as":0,"sq":0,"hop":0,"jit":0,"scan":0,"knit":0,"look":0.6,"br":0.018,"sm":0.5,"mo":0,"lp":0]
    private static func mood(_ o: P) -> P { base.merging(o) { $1 } }
    static let moods: [AvatarMood: P] = [
        .idle: mood(["sm":0.4,"eo":0.80,"lt":0.04,"gy":-0.03,"en":0.34,"sp":0.22,"wv":0.2,"re":0.72,"ha":0.35,"br":0.03]),
        .wait: mood(["eo":0.92,"en":0.48,"sp":0.32,"wv":0.35,"ha":0.5,"look":1,"ti":0.05,"br":0.025]),
        .think: mood(["gx":0.17,"gy":0.17,"eo":0.9,"en":0.85,"sp":0.9,"knit":1,"re":0.84,"ti":0.07,"look":0.1,"ha":0.7]),
        .read: mood(["eo":0.78,"lt":0.10,"gy":-0.06,"en":0.7,"sp":0.8,"wv":0.6,"scan":1,"look":0,"lp":1]),
        .focus: mood(["eo":0.82,"lt":0.12,"gy":-0.05,"en":0.85,"sp":1.2,"wv":0.92,"re":0.82,"look":0.15,"ha":0.7,"lp":1]),
        .busy: mood(["eo":1.0,"en":0.95,"sp":2.0,"wv":0.55,"re":0.90,"jit":1,"look":0.1,"ha":1,"lp":1]),
        .listen: mood(["eo":1.08,"ew":1.05,"en":0.8,"sp":0.5,"wv":0.7,"look":1,"ti":0.10,"ha":0.9,"sm":0.45,"br":0.03]),
        .talk: mood(["eo":0.95,"en":0.9,"sp":1.0,"wv":0.7,"look":0.9,"ti":0.03,"ha":0.9,"sm":0.6,"mo":1]),
        .fail: mood(["sm":0.12,"eo":0.72,"la":0.55,"gy":-0.15,"gx":-0.06,"en":0.42,"sp":0.2,"wv":0.05,"re":0.62,"fl":0.9,"sc":0.94,"sq":-0.04,"ti":-0.09,"ha":0.25,"look":0]),
        .happy: mood(["sm":1,"cr":1,"en":1,"sp":1.8,"wv":0.7,"re":0.92,"ri":1,"hop":1,"ha":1.1,"look":0.2]),
        .need: mood(["sm":0.55,"eo":1.18,"ew":1.08,"sc":1.05,"en":0.9,"sp":0.9,"wv":0.6,"re":0.85,"pu":1,"gy":0.05,"look":1,"ha":0.9,"ti":0.08])]
    static let amber = (1.0,0.58,0.27)
    static let feelings: [String: (P,(Double,Double,Double))] = [
        "curious": (["sm":0.5,"eo":1.12,"as":0.13,"ti":0.17,"re":1.13,"cr":0,"la":0,"lt":0],(0.98,0.76,0.36)),
        "delighted": (["sm":1,"cr":1,"ri":0.9,"en":1,"la":0,"lt":0,"ha":1.1],(1,0.70,0.24)),
        "proud": (["sm":0.85,"cr":0.55,"gy":0.10,"sc":1.05,"wv":1,"sq":0.03,"la":0,"lt":0,"en":0.95],(1,0.64,0.30)),
        "amused": (["sm":0.9,"cr":0.70,"ti":-0.15,"as":-0.10,"ri":0.35,"la":0,"lt":0],(1,0.52,0.48)),
        "warm": (["sm":0.85,"cr":0.42,"ti":0.08,"wv":0.8,"look":1,"eo":0.95,"la":0,"lt":0,"en":0.8,"ha":0.95],(1,0.48,0.36)),
        "unsure": (["sm":0.12,"la":0.38,"gx":-0.15,"eo":0.82,"wv":0.05,"fl":0.45,"ti":-0.11,"cr":0],(0.80,0.56,0.86)),
        "concerned": (["sm":0.08,"la":0.62,"eo":1.0,"re":0.56,"wv":0.7,"cr":0,"lt":0.02],(0.66,0.62,0.96)),
        "determined": (["sm":0.4,"la":-0.55,"lt":0.17,"eo":0.92,"wv":1,"re":0.80,"en":1,"cr":0],(1,0.42,0.16))]

    /// Which body it has (Settings): 0 warm lantern, 1 pearl, 2 soft dark glass, 3 a small figure with arms and feet.
    static let names = ["Lantern", "Pearl", "Glass", "Buddy"], key = "avatarLook", buddy = 3
    static var chosen: Int { UserDefaults.standard.object(forKey: key) == nil ? buddy : UserDefaults.standard.integer(forKey: key) }
    /// The part of its 200-point window it fills: this takes the clicks, the rest lets them through.
    static var figure: CGRect { chosen == buddy ? CGRect(x: 58, y: 48, width: 84, height: 126) : CGRect(x: 44, y: 44, width: 112, height: 112) }
    static let shader = """
    #include <metal_stdlib>
    using namespace metal;
    enum { T,EO,EW,LT,LA,CR,GX,GY,TI,SC,EN,WV,RE,RI,FL,HA,PU,AS,JB,PH,OX,OY,SQ,CRr,CG,CB,BL,YAW,LX,LY,DAY,SM,MO,LP };
    #if LOOK == 3   // the head is the face the others have; body, arms and feet hang under it
    constant float R = 0.36, HY = 0.20;
    #else
    constant float R = 0.56, HY = 0.0;
    #endif
    #if LOOK == 2   // soft glass
    constant float3 DARK0 = float3(.10,.075,.075), DARK1 = float3(.235,.185,.17), DAY0 = float3(.86,.80,.77), DAY1 = float3(.99,.965,.945); constant float STR = .30; constant bool PALE = false;
    #elif LOOK == 0 // little lantern
    constant float3 DARK0 = float3(.335,.18,.13), DARK1 = float3(.52,.335,.25), DAY0 = float3(.95,.72,.58), DAY1 = float3(1.0,.90,.81); constant float STR = .05; constant bool PALE = true;
    #elif LOOK == 3 // buddy
    constant float3 DARK0 = float3(.10,.27,.27), DARK1 = float3(.22,.47,.45), DAY0 = float3(.42,.76,.72), DAY1 = float3(.80,.95,.91); constant float STR = .03; constant bool PALE = true;
    #else           // moon pearl
    constant float3 DARK0 = float3(.22,.215,.25), DARK1 = float3(.395,.385,.42), DAY0 = float3(.85,.84,.88), DAY1 = float3(.985,.98,.985); constant float STR = .05; constant bool PALE = true;
    #endif
    struct Q { float4 pos [[position]]; float2 p; };
    struct L { float4 pos [[position]]; float side; float b; float3 c; };
    static float2 toScreen(float2 p, constant float *u) { float2 q = p*float2(1-u[SQ]*.5,1+u[SQ])*R*u[SC]; float c=cos(u[TI]), s=sin(u[TI]); return float2(q.x*c+q.y*s,-q.x*s+q.y*c)+float2(u[OX],u[OY]+HY); }
    static float2 toBody(float2 q, constant float *u) { q -= float2(u[OX],u[OY]+HY); float c=cos(u[TI]), s=sin(u[TI]); q = float2(q.x*c-q.y*s,q.x*s+q.y*c); return q/(R*u[SC])/float2(1-u[SQ]*.5,1+u[SQ]); }
    vertex Q quadV(uint i [[vertex_id]], constant float *u [[buffer(0)]]) { float2 v = float2((i&1)*2.0-1.0,(i>>1)*2.0-1.0); Q o; o.pos=float4(v,0,1); o.p=toBody(v,u); return o; }
    static float a0(float s) { return sin(s*6.2831853*2)*1.6; }
    static float3 rotY(float3 p,float a){ float c=cos(a),s=sin(a); return float3(c*p.x+s*p.z,p.y,-s*p.x+c*p.z); }
    static float3 rotX(float3 p,float a){ float c=cos(a),s=sin(a); return float3(p.x,c*p.y-s*p.z,s*p.y+c*p.z); }
    static float3 strand(float s, float i, float f, constant float *u) {
      float a = s*6.2831853, t = u[T], ph = i*2.4;
      float3 lo = float3(sin(a*2+ph+t*.31)+.35*sin(a*5-ph+t*.4), sin(a*3+ph*1.7-t*.23)+.3*sin(a*4+t*.33), cos(a+ph*.6+t*.27)+.4*cos(a*4+ph))*.56;
      float r = .66+.27*cos(3*a); float3 kn = float3(r*cos(2*a),r*sin(2*a),.42*sin(3*a)); kn = rotX(rotY(kn,ph),ph*.7+.5);
      float3 p = mix(lo,kn,u[WV]);
      p += (f-1.5)*.05*float3(sin(a*3+ph+t),cos(a*2-t*.8),sin(a*4+t*.6))*(1.6-u[WV]);
      p += normalize(p+1e-3)*u[RI]*.11*sin(a*6-t*2.6+ph);
      p = rotX(rotY(p,u[PH]*.35+u[YAW]),-.25);
      float re = u[RE]; p *= re/max(1.0,length(p)*1.02);
      float out = max(0.0,re-.92); p.xy += float2(u[LX],u[LY])*out*(.5+.5*sin(a+ph))*1.1;
      return p; }
    static float2 proj(float3 p) { return p.xy*3.6/(3.6-p.z); }
    vertex L strandV(uint vi [[vertex_id]], uint ii [[instance_id]], constant float *u [[buffer(0)]]) {
      float i = float(ii/8), f = float(ii%4), wide = float((ii/4)%2);
      float s = float(vi/2)/160.0, sd = float(vi%2)*2.0-1.0; float3 p = strand(s,i,f,u); float2 a = proj(p), b = proj(strand(s+.002,i,f,u));
      float2 d = b-a; d /= max(1e-5,length(d)); float near = .5+.5*clamp(p.z/.9,-1.0,1.0);
      float w = mix(.013,.085,wide)*(.65+.6*near); float2 q = a+float2(-d.y,d.x)*sd*w;
      float on = clamp(u[JB]-i,0.0,1.0); float pulse = pow(.5+.5*sin(6.2831853*(s*2-u[PH]*.42)+i*1.9+f*.5),7.0);
      float fk = 1-u[FL]*(.5+.5*sin(u[T]*1.1+i*2.1+a0(s)))*.8;
      float3 pal[5] = { float3(1,.62,.26),float3(1,.42,.32),float3(1,.80,.46),float3(.96,.38,.52),float3(1,.52,.18) };
      float3 tint = float3(u[CRr],u[CG],u[CB]); float2 fc = (a-float2(u[GX]*.9,.03+u[GY]*.9))/float2(.62,.36); float face = 1-.68*exp(-dot(fc,fc)*1.1);
      L o; o.pos=float4(toScreen(q,u),0,1); o.side=sd; o.c=mix(pal[ii/8],tint,.55)+pulse*.22;
      o.b=(mix(.20,1.0,on))*(.25+.75*near)*(.40+.60*pulse)*u[EN]*1.0*face*fk*STR*mix(.95,.13,wide)*mix(1.0,.55,f/3.0); return o; }
    // Light theme: the strands are ink on pale glass, not light in dark glass.
    fragment float4 strandDayF(L i [[stage_in]]) { float g = max(0.0,exp(-i.side*i.side*3.6)-.027); float a = min(.85,g*i.b*1.5); return float4(i.c*float3(.78,.60,.52)*a,a); }
    fragment float4 strandF(L i [[stage_in]]) { float g = exp(-i.side*i.side*3.6)-.027; float3 c = min(i.c*max(0.0,g)*i.b,i.c*.42); return float4(c,min(1.0,max(c.r,max(c.g,c.b)))*.55); }
    static float edge(float2 p, constant float *u) { float a = atan2(p.y,p.x); return length(p)/(1+u[RI]*.009*sin(a*5+u[T]*2.2)+.006*sin(a*3+u[T]*.9)); }
    static float smin(float a,float b,float k) { float h = max(k-abs(a-b),0.0)/k; return min(a,b)-h*h*k*.25; }
    static float ell(float2 p,float2 c,float2 r) { return (length((p-c)/r)-1)*min(r.x,r.y); }
    static float seg(float2 p,float2 a,float2 b,float r) { float2 d = b-a; return length(p-a-d*clamp(dot(p-a,d)/dot(d,d),0.0,1.0))-r; }
    static float4 over(float4 a,float4 b) { return a+b*(1-a.a); }
    // Buddy's body, arms, feet and the little light on its head. It waves when a chat needs you, throws its arms up when one is done, and holds a laptop while chats work.
    static float4 figureF(float2 p, constant float *u) {
      float w = fwidth(p.x), t = u[T]; float3 tint = float3(u[CRr],u[CG],u[CB]);
      float d = ell(p,float2(0,-1.26),float2(.50,.50)); d = smin(d,min(ell(p,float2(-.25,-1.78),float2(.22,.14)),ell(p,float2(.25,-1.78),float2(.22,.14))),.10);
      float up = clamp(u[RI],0.0,1.0), wave = clamp(u[PU],0.0,1.0), lp = clamp(u[LP],0.0,1.0);
      for (int k=0;k<2;k++) { float sg = k*2.0-1.0, l = max(up,k==1 ? wave : 0.0); float sway = sin(t*1.1+sg)*.025+(k==1 ? wave*.10*sin(t*3.6) : 0.0);
        float2 hand = mix(float2(.74,-1.46),float2(.98,-.86),l); hand = mix(hand,float2(.44,-1.46),lp*(1-l)); hand.x += sway;
        d = smin(d,seg(p,float2(sg*.42,-1.06),float2(sg*hand.x,hand.y),.125),.08); }
      float m = 1-smoothstep(-w,w,d), hi = smoothstep(-1.95,-.85,p.y);
      float3 c = mix(mix(DARK0,DARK1,hi),mix(DAY0,DAY1,hi),u[DAY])*mix(1.0,.86,smoothstep(-.10,0.0,d))*mix(1.0,.80,smoothstep(-1.18,-.95,p.y));
      float chest = length(p-float2(0,-1.24)); c = mix(c,mix(tint,float3(1,.95,.88),.25),(1-smoothstep(.07-w,.07+w,chest))*(.35+.55*u[EN])); c += tint*exp(-chest*chest*30)*.12*u[EN]*(1-u[DAY]);
      float4 o = float4(c,1)*m*.97;
      float2 b = abs(p-float2(0,-1.42))-float2(.40,.22); float ld = length(max(b,0.0))+min(max(b.x,b.y),0.0)-.05, lm = (1-smoothstep(-w,w,ld))*lp;
      float3 lc = mix(mix(float3(.07,.09,.11),float3(.15,.19,.22),smoothstep(-1.7,-1.1,p.y)),mix(float3(.18,.26,.30),float3(.28,.38,.42),smoothstep(-1.7,-1.1,p.y)),u[DAY]);
      lc = mix(lc,tint,(1-smoothstep(.055-w,.055+w,length(p-float2(0,-1.42))))*.85); o = over(float4(lc,1)*lm,o);
      float st = 1-smoothstep(-w,w,seg(p,float2(0,.94),float2(.03,1.24),.028)); o = over(float4(mix(DARK1,DAY0*.8,u[DAY]),1)*st,o);
      float2 tp = p-float2(.04,1.33); float tl = length(tp), tm = 1-smoothstep(.095-w,.095+w,tl); o = over(float4(mix(tint,float3(1,.95,.88),.2)*(.55+.45*u[EN]),1)*tm,o);
      float g = exp(-tl*9)*.35*u[HA]*(1-o.a); return o+float4(tint*g,g); }
    fragment float4 backF(Q i [[stage_in]], constant float *u [[buffer(0)]]) {
      float r = edge(i.p,u), w = fwidth(r); float3 tint = float3(u[CRr],u[CG],u[CB]);
      float in = 1-smoothstep(1-w,1+w*.5,r); float2 p = i.p;
      float up = smoothstep(-1.0,1.0,p.y); float3 c = mix(mix(DARK0,DARK1,up),mix(DAY0,DAY1,up),u[DAY]);
      float glow = u[EN]*.20*exp(-dot(p,p)*2.4)+(.10+.30*u[EN])*smoothstep(.62,1.0,r)*smoothstep(.25,-1.0,p.y);
      c = mix(c+tint*glow,mix(c,tint,min(1.0,glow*1.1)),u[DAY]);
      c = mix(c,float3(.62,.63,.66),u[DAY]*.55*smoothstep(.955,1.0,r));
      float h = max(0.0,r-1), halo = (exp(-h*5.5)*.42+exp(-h*16)*.25)*u[HA]*(PALE ? mix(.45,1.0,u[DAY]) : 1.0)*smoothstep(.72,.25,h);
      float ring = u[PU]*exp(-pow((h-fract(u[T]*.28)*.55)*22,2))*(1-fract(u[T]*.28))*.42*step(1.0,r);
      float a = clamp(halo+ring,0.0,1.0)*(1-in); 
      #if LOOK == 3
      a *= .55; return over(over(float4(c,1)*in*.98,figureF(p,u)),float4(tint*a,a));
      #endif
      return float4(c*in*.95+tint*a,in*.95+a); }
    static float smax(float a,float b,float k) { float h = max(k-abs(a-b),0.0)/k; return max(a,b)+h*h*k*.25; }
    fragment float4 eyeF(Q i [[stage_in]], constant float *u [[buffer(0)]]) {
      float r2 = dot(i.p,i.p); if (r2 > .98) return float4(0); float3 n = float3(i.p,sqrt(1-r2));
      n = rotX(rotY(n,-u[GX]*1.5),u[GY]*1.5); float2 q = float2(atan2(n.x,n.z),asin(clamp(n.y,-1.0,1.0)));
      float best = 1e3, spark = 0, cheek = 0;
      for (int k=0;k<2;k++) { float sg = k*2.0-1.0; float2 e = q-float2(sg*.36,.03); float big = 1+sg*u[AS];
        float hw = .125*u[EW]*big*(1+.30*u[CR]), h = max(.022,.170*u[EO]*u[BL]*big*(1-.22*u[CR]));
        float2 d2 = abs(e)-max(float2(0),float2(hw,h)-min(hw,h)); float d = length(max(d2,0.0))+min(max(d2.x,d2.y),0.0)-min(hw,h);
        float lid = e.y-(h*(1-2*u[LT])-u[LA]*(e.x*sg+.03)*.60); if (u[LT]>.01 || abs(u[LA])>.01) d = smax(d,lid*.8,.075);
        float rc = .19; if (u[CR]>.01) d = smax(d,rc-length(e-float2(0,-h-rc+u[CR]*h*1.30)),.05);
        best = min(best,d);
        float2 cl = e-float2(-.035,h*.38); spark += (1-smoothstep(.030,.042,length(cl)))*step(.09,h)*(1-u[CR]);
        float2 ck = (e-float2(sg*.13,-.27))/float2(.13,.075); cheek += exp(-dot(ck,ck)*1.6); }
      float2 m = q-float2(0,-.265); float mw = .095+.055*u[SM], kv = 3.2*(u[SM]-.10), ox = clamp(m.x,-mw,mw);
      float line = length(float2(m.x-ox,m.y-kv*(ox*ox-mw*mw*.5)))-.0135;                      // a small smile
      float2 me = m/float2(.085,.018+.075*u[MO]); float hole = (length(me)-1)*.045;               // talking
      float mouth = mix(line,hole,smoothstep(.0,.25,u[MO])); float mwid = max(fwidth(mouth),.004), mk = 1-smoothstep(-mwid,mwid,mouth);
      float w = max(fwidth(best),.004), core = 1-smoothstep(-w,w,best); float3 tint = float3(u[CRr],u[CG],u[CB]);
      float out = max(0.0,best), gl = exp(-out*15)*.55*(.5+.5*u[EN]), sh = exp(-out*7)*.55;
      float3 hot = mix(mix(tint,float3(.90,.79,.65),.6),float3(.90,.79,.65),smoothstep(0.0,-.055,best));
      float3 ink = float3(.10,.10,.11); ink = mix(float3(.055,.03,.03),float3(.17,.105,.10),u[DAY]); float pale = PALE ? 1.0 : u[DAY]; hot = mix(hot,ink,pale); gl *= PALE ? 0.0 : (.55-.55*u[DAY]); sh *= PALE ? 0.0 : (1-u[DAY])*.5;
      hot = mix(hot,float3(1,.97,.94),clamp(spark,0.0,1.0)*pale*core); float3 mc = mix(float3(.90,.79,.65),ink,pale);
      float fade = smoothstep(.98,.80,r2); float3 blush = mix(tint,float3(1,.42,.38),.6); float ca = clamp(cheek,0.0,1.0)*(.16+.20*u[SM])*(PALE ? 1.0 : .7);
      float4 o = float4(mix(tint*gl,hot,core),mix(max(sh,gl),1.0,core)); o += float4(blush*ca,ca)*(1-o.a)*(1-core);
      o = mix(o,float4(mc,1),mk*(1-core)); return o*fade; }
    fragment float4 frontF(Q i [[stage_in]], constant float *u [[buffer(0)]]) {
      float r = edge(i.p,u); if (r > 1.01) return float4(0); float r2 = min(1.0,r*r), nz = sqrt(1-r2); float w = fwidth(r); float in = 1-smoothstep(1-w,1+w*.5,r);
      float3 tint = float3(u[CRr],u[CG],u[CB]); float fr = pow(1-nz,3.2);
      float2 h = i.p-float2(-.40,.62); h = float2(h.x*.83+h.y*.55,-h.x*.55+h.y*.83); float sp = exp(-(h.x*h.x*11+h.y*h.y*75))*.30;
      float2 g = i.p-float2(.55,-.66); float s2 = exp(-dot(g,g)*42)*.16;
      float3 c = mix(tint,float3(1,.93,.88),.45)*fr*.50+float3(1,.96,.93)*sp+tint*s2; c *= in*(1-.55*u[DAY]); return float4(c,max(c.r,max(c.g,c.b))*.8); }
    """
}

/// Draws the avatar: warm light inside dark glass, or ink in pale glass in the light theme (`day`), or a small figure (Buddy). Made to be looked at all day: it's lively for a moment when
/// something changes, then settles; nothing flickers (limits are checked by tools/test_avatar_mac.sh).
final class AvatarRenderer: NSObject, MTKViewDelegate {
    let dev: MTLDevice, q: MTLCommandQueue, back, line, lineDay, eye, front: MTLRenderPipelineState
    var cur = AvatarLook.base, state = AvatarState(), jobsNow = 0.0, tint = AvatarLook.amber, look = CGPoint.zero, lookNow = CGPoint.zero
    var swing = 0.0, swingNow = 0.0, phase = 0.0, blinkAt = -9.0, nextBlink = 2.0, sac = CGPoint.zero, sacNow = CGPoint.zero, nextSac = 1.0, lively = 1.0, seen = "", dim = 1.0, pop = 1.0, jumpAt = -9.0, t = 0.0, last = 0.0, dayNow = -1.0
    var day = false  // the light theme; it fades over
    var onFrame: ((Double) -> Void)?  // before each picture: the panel moves the window
    /// nil when this Mac can't draw it (no Metal, or the shader doesn't compile): no avatar, and the app carries on.
    override init() { fatalError("use make()") }
    static func make() -> AvatarRenderer? {
        guard let dev = MTLCreateSystemDefaultDevice(), let q = dev.makeCommandQueue(), let lib = try? dev.makeLibrary(source: "#define LOOK \(AvatarLook.chosen)\n" + AvatarLook.shader, options: nil) else { return nil }
        func pipe(_ v: String, _ f: String) -> MTLRenderPipelineState? {
            let d = MTLRenderPipelineDescriptor(); d.vertexFunction = lib.makeFunction(name: v); d.fragmentFunction = lib.makeFunction(name: f)
            let a = d.colorAttachments[0]!; a.pixelFormat = .bgra8Unorm; a.isBlendingEnabled = true
            a.sourceRGBBlendFactor = .one; a.sourceAlphaBlendFactor = .one; a.destinationAlphaBlendFactor = .oneMinusSourceAlpha
            a.destinationRGBBlendFactor = f == "strandF" ? .oneMinusSourceColor : .oneMinusSourceAlpha  // crossing strands never add up to white
            return try? dev.makeRenderPipelineState(descriptor: d) }
        guard let b = pipe("quadV", "backF"), let l = pipe("strandV", "strandF"), let ld = pipe("strandV", "strandDayF"), let e = pipe("quadV", "eyeF"), let f = pipe("quadV", "frontF") else { return nil }
        return AvatarRenderer(dev, q, b, l, ld, e, f) }
    private init(_ dev: MTLDevice, _ q: MTLCommandQueue, _ b: MTLRenderPipelineState, _ l: MTLRenderPipelineState, _ ld: MTLRenderPipelineState, _ e: MTLRenderPipelineState, _ f: MTLRenderPipelineState) {
        self.dev = dev; self.q = q; back = b; line = l; lineDay = ld; eye = e; front = f; super.init() }
    /// You clicked it: one small hop.
    func jump() { jumpAt = t }
    func step(_ dt: Double) -> [Float] {
        t += dt; let k = (1-exp(-dt*5.5)), k2 = (1-exp(-dt*7)), f = state.feeling.flatMap { AvatarLook.feelings[$0] }, fk = f == nil ? 0 : state.strength, w = f?.1 ?? AvatarLook.amber
        for (key,v0) in AvatarLook.moods[state.mood]! { var v = v0; if let fv = f?.0[key] { v += (fv-v)*fk }; cur[key]! += (v-cur[key]!)*k }
        func mix(_ a: Double,_ b: Double) -> Double { a+(b-a)*fk }
        tint.0 += (mix(AvatarLook.amber.0,w.0)-tint.0)*k; tint.1 += (mix(AvatarLook.amber.1,w.1)-tint.1)*k; tint.2 += (mix(AvatarLook.amber.2,w.2)-tint.2)*k
        dayNow = dayNow < 0 ? (day ? 1 : 0) : dayNow+((day ? 1 : 0)-dayNow)*k  // no fade on the first picture
        jobsNow += (Double(min(5,state.jobs))-jobsNow)*k
        lookNow.x += (look.x-lookNow.x)*k2; lookNow.y += (look.y-lookNow.y)*k2; swingNow += (swing-swingNow)*(1-exp(-dt*9)); swing *= exp(-dt*5)
        func g(_ s: String) -> Double { cur[s]! }
        let what = state.mood.rawValue+(state.feeling ?? ""); if seen != what { seen = what; lively = 1 }; lively = max(0,lively-dt/10)
        let still = NSWorkspace.shared.accessibilityDisplayShouldReduceMotion, mv = still ? 0.12 : 0.38+0.62*lively*lively*(3-2*lively)
        phase += dt*min(1.2,g("sp"))*0.55*mv
        do { if t > nextBlink { blinkAt = t; nextBlink = t+(Double.random(in: 0...1) < 0.15 ? 0.32 : Double.random(in: 2.4...6)) }
            if t > nextSac { sac = Double.random(in: 0...1) < 0.4 ? .zero : CGPoint(x: Double.random(in: -0.05...0.05), y: Double.random(in: -0.03...0.03)); nextSac = t+Double.random(in: 0.7...2.8) } }
        sacNow.x += (sac.x-sacNow.x)*(1-exp(-dt*22)); sacNow.y += (sac.y-sacNow.y)*(1-exp(-dt*22))
        let bd = abs(t-blinkAt-0.09), bl = bd < 0.09 ? 0.06+0.94*bd/0.09 : 1, lk = g("look"), hop = g("hop")*mv*abs(sin(t*2.6))+(still || t-jumpAt > 0.45 ? 0 : sin((t-jumpAt)/0.45*Double.pi)*0.9), j = g("jit")*mv
        let gx = g("gx")+sacNow.x+lookNow.x*0.24*lk+g("scan")*asin(sin(t*2.4))*0.085+j*sin(t*2.7)*0.10, gy = g("gy")+sacNow.y+lookNow.y*0.18*lk+j*sin(t*1.9)*0.04
        let wv = g("wv")+(0.5-0.5*cos(t*0.75)-g("wv"))*g("knit"), br = sin(t*1.1)*g("br")
        let a: [Double] = [t,g("eo"),g("ew"),g("lt"),g("la"),g("cr"),gx,gy,g("ti")+sin(t*0.7)*0.025+swingNow+g("hop")*mv*sin(t*2.6)*0.05,g("sc")*(1+br)*pop,g("en")*(0.80+0.20*mv)*dim*(1+0.05*sin(t*1.1)),wv,g("re"),g("ri")*mv,g("fl"),g("ha")*0.62*(0.7+0.3*mv)*dim*(1+0.10*sin(t*1.1)),g("pu"),g("as"),jobsNow,phase,sin(t*0.6)*0.015+lookNow.x*0.02*lk,sin(t*1.1)*0.018+hop*0.09-0.02,g("sq")+hop*0.05-br*0.4,tint.0,tint.1,tint.2,bl,gx*0.9,lookNow.x,lookNow.y,dayNow,g("sm"),g("mo")*(still ? 0.3 : 0.35+0.65*abs(sin(t*5.1)*sin(t*3.3+1))),g("lp")]
        return a.map { Float($0) } }
    func encode(_ pass: MTLRenderPassDescriptor,_ cb: MTLCommandBuffer,_ u: [Float]) {
        let e = cb.makeRenderCommandEncoder(descriptor: pass)!; e.setVertexBytes(u, length: u.count*4, index: 0); e.setFragmentBytes(u, length: u.count*4, index: 0)
        func quad(_ p: MTLRenderPipelineState) { e.setRenderPipelineState(p); e.drawPrimitives(type: .triangleStrip, vertexStart: 0, vertexCount: 4) }
        quad(back); e.setRenderPipelineState(u[30] > 0.5 ? lineDay : line); e.drawPrimitives(type: .triangleStrip, vertexStart: 0, vertexCount: 322, instanceCount: 40); quad(eye); quad(front); e.endEncoding() }
    func mtkView(_ v: MTKView, drawableSizeWillChange s: CGSize) {}
    func draw(in v: MTKView) { let now = CACurrentMediaTime(), dt = last == 0 ? 0.03 : min(0.1,now-last); last = now; onFrame?(dt)
        if let f = v.window?.frame { let m = NSEvent.mouseLocation; look = CGPoint(x: max(-1,min(1,(m.x-f.midX)/500)), y: max(-1,min(1,(m.y-f.midY)/400))) }
        let u = step(dt)
        guard let p = v.currentRenderPassDescriptor, let d = v.currentDrawable, let cb = q.makeCommandBuffer() else { return }; encode(p,cb,u); cb.present(d); cb.commit() }
}
