import { useEffect, useRef } from 'react';
import { TR } from '../../i18n/tr';
import { createArkScene } from '../../scene';
import type { ArkSceneHandle } from '../../scene';

function readDebugTime(): number | undefined {
  if (typeof window.DEBUG_T === 'number' && !Number.isNaN(window.DEBUG_T)) {
    return window.DEBUG_T;
  }
  const qs = new URLSearchParams(window.location.search);
  if (!qs.has('t')) return undefined;
  const parsed = Number.parseFloat(qs.get('t') ?? '');
  return Number.isNaN(parsed) ? undefined : parsed;
}

export function Hero() {
  const stageRef = useRef<HTMLElement | null>(null);
  const canvasRef = useRef<HTMLCanvasElement | null>(null);
  const tag0Ref = useRef<HTMLDivElement | null>(null);
  const tag1Ref = useRef<HTMLDivElement | null>(null);
  const tag2Ref = useRef<HTMLDivElement | null>(null);
  const stateRef = useRef<HTMLDivElement | null>(null);
  const wordRef = useRef<HTMLDivElement | null>(null);
  const metaRef = useRef<HTMLDivElement | null>(null);
  const phaseRef = useRef<HTMLDivElement | null>(null);
  const sceneRef = useRef<ArkSceneHandle | null>(null);

  useEffect(() => {
    const stage = stageRef.current;
    const canvas = canvasRef.current;
    const t0 = tag0Ref.current;
    const t1 = tag1Ref.current;
    const t2 = tag2Ref.current;
    const state = stateRef.current;
    const word = wordRef.current;
    const meta = metaRef.current;
    const phase = phaseRef.current;

    if (!stage || !canvas || !t0 || !t1 || !t2 || !state || !word || !meta || !phase) {
      return;
    }

    const handle = createArkScene({
      canvas,
      stage,
      overlay: {
        tags: [t0, t1, t2],
        state,
        word,
        meta,
        phase,
      },
      debugTime: readDebugTime(),
    });
    sceneRef.current = handle;

    return () => {
      sceneRef.current = null;
      handle.dispose();
    };
  }, []);

  const handleRestart = () => {
    sceneRef.current?.restart();
  };

  return (
    <section className="hero" id="stage" ref={stageRef}>
      <canvas id="gl" aria-hidden="true" ref={canvasRef} />
      <div className="scrim" />
      <div className="frame" />
      <nav aria-label={TR.nav.ariaLabel}>
        <a className="brand" href="#">
          <i />
          {TR.nav.brand}
        </a>
        <div className="links">
          {TR.nav.links.map((link) => (
            <a key={link.href} href={link.href}>
              {link.label}
            </a>
          ))}
        </div>
        <a className="btn primary small" href={TR.nav.cta.href}>
          {TR.nav.cta.label}
        </a>
      </nav>
      <div className="tag" id="t0" ref={tag0Ref}>
        <b>
          <i className="lbl">{TR.watchers.prefix}</i>
          {TR.watchers.codes[0]}
        </b>
        <span>{TR.watchers.waiting}</span>
      </div>
      <div className="tag" id="t1" ref={tag1Ref}>
        <b>
          <i className="lbl">{TR.watchers.prefix}</i>
          {TR.watchers.codes[1]}
        </b>
        <span>{TR.watchers.waiting}</span>
      </div>
      <div className="tag" id="t2" ref={tag2Ref}>
        <b>
          <i className="lbl">{TR.watchers.prefix}</i>
          {TR.watchers.codes[2]}
        </b>
        <span>{TR.watchers.waiting}</span>
      </div>
      <div className="state" id="st" aria-live="polite" ref={stateRef}>
        <div className="word" id="word" ref={wordRef}>
          {TR.outcomes.ok}
        </div>
        <div className="meta" id="meta" ref={metaRef}>
          {TR.state.meta(TR.state.initialVersion)}
        </div>
        <div className="phase" id="phase" ref={phaseRef} />
      </div>
      <div className="panel">
        <h1>
          {TR.hero.headingLine1}
          <br />
          {TR.hero.headingLine2}
        </h1>
        <div className="side">
          <p>{TR.hero.body}</p>
          <div className="actions">
            <button className="btn primary" id="run" type="button" onClick={handleRestart}>
              {TR.hero.primaryAction}
            </button>
            <a className="btn ghost" href={TR.hero.secondaryAction.href}>
              {TR.hero.secondaryAction.label}
            </a>
          </div>
        </div>
      </div>
      <p className="sim">{TR.hero.simulationNote}</p>
    </section>
  );
}
