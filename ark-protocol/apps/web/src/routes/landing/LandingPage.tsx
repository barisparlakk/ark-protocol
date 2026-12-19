import { type MouseEvent, useEffect, useMemo, useRef } from 'react';
import { TR } from '../../i18n/tr';
import { challengeWindow, ease } from '../../scene/scenario';
import type { ArkSceneHandle } from '../../scene/types';
import { Hero } from './Hero';
import { StorySections } from './StorySections';
import { TestnetSection } from './TestnetSection';
import {
  HERO_POSE_NARROW,
  HERO_POSE_WIDE,
  STORY_STEPS,
  evaluateStep,
  getStepPose,
  lerpPose,
  readDebugMode,
} from './storyConfig';

interface StepScrollRange {
  start: number;
  end: number;
}

function computeStepRanges(sections: Array<HTMLElement | null>): StepScrollRange[] {
  const vh = window.innerHeight || 1;
  const maxScrollY = Math.max(0, document.documentElement.scrollHeight - vh);
  return STORY_STEPS.map((_, idx) => {
    const el = sections[idx];
    if (!el) {
      return { start: 0, end: maxScrollY };
    }
    const rect = el.getBoundingClientRect();
    const top = rect.top + window.scrollY;
    const bottom = top + el.offsetHeight;
    const start = Math.max(0, top - vh * 0.5);
    const end = idx < STORY_STEPS.length - 1 ? Math.max(start + 1, bottom - vh * 0.5) : maxScrollY;
    return { start, end: Math.max(start + 1, end) };
  });
}

export function LandingPage() {
  const debugMode = useMemo(() => readDebugMode(), []);

  const stageRef = useRef<HTMLDivElement | null>(null);
  const canvasRef = useRef<HTMLCanvasElement | null>(null);
  const scrimRef = useRef<HTMLDivElement | null>(null);
  const tag0Ref = useRef<HTMLDivElement | null>(null);
  const tag1Ref = useRef<HTMLDivElement | null>(null);
  const tag2Ref = useRef<HTMLDivElement | null>(null);
  const stateRef = useRef<HTMLDivElement | null>(null);
  const wordRef = useRef<HTMLDivElement | null>(null);
  const metaRef = useRef<HTMLDivElement | null>(null);
  const phaseRef = useRef<HTMLDivElement | null>(null);
  const sceneRef = useRef<ArkSceneHandle | null>(null);
  const lenisRef = useRef<{ scrollTo: (target: string | HTMLElement) => void } | null>(null);

  const sectionRefs = useRef<Array<HTMLElement | null>>([null, null, null, null]);
  const challengeFillRef = useRef<HTMLDivElement | null>(null);
  const challengeTrackRef = useRef<HTMLDivElement | null>(null);
  const challengeLabelRef = useRef<HTMLSpanElement | null>(null);

  const initialStoryT =
    debugMode.kind === 'story'
      ? STORY_STEPS[debugMode.step - 2].tStart +
        debugMode.p *
          (STORY_STEPS[debugMode.step - 2].tEnd - STORY_STEPS[debugMode.step - 2].tStart)
      : STORY_STEPS[0].tStart;

  useEffect(() => {
    const stage = stageRef.current;
    const canvas = canvasRef.current;
    const scrim = scrimRef.current;
    const t0 = tag0Ref.current;
    const t1 = tag1Ref.current;
    const t2 = tag2Ref.current;
    const stateEl = stateRef.current;
    const word = wordRef.current;
    const meta = metaRef.current;
    const phase = phaseRef.current;

    if (!stage || !canvas || !scrim || !t0 || !t1 || !t2 || !stateEl || !word || !meta || !phase) {
      return;
    }

    let cancelled = false;
    let disposeScroll: (() => void) | null = null;
    const reduce = window.matchMedia('(prefers-reduced-motion: reduce)').matches;

    const updateChallengeUI = (T: number): void => {
      const cw = challengeWindow(T);
      if (challengeFillRef.current) {
        challengeFillRef.current.style.transform = `scaleX(${cw.frac})`;
      }
      if (challengeTrackRef.current) {
        challengeTrackRef.current.setAttribute('aria-valuenow', String(Math.round(cw.frac * 100)));
      }
      if (challengeLabelRef.current) {
        challengeLabelRef.current.textContent = TR.story.step4.remaining(cw.remainingSeconds);
      }
    };

    const syncFromScroll = (scene: ArkSceneHandle | null): void => {
      const ranges = computeStepRanges(sectionRefs.current);
      const scrollY = window.scrollY;
      const narrow = stage.clientWidth < 760;
      const storyStart = ranges[0]?.start ?? window.innerHeight * 0.5;

      if (scrollY <= 10) {
        scrim.style.opacity = '1';
        stateEl.classList.remove('state--hidden');
        scene?.setStoryLayout(false);
        scene?.setDriver({ mode: 'loop' });
        scene?.setCamera(null);
        updateChallengeUI(STORY_STEPS[0].tStart);
        return;
      }

      if (scrollY < storyStart) {
        const blend = Math.min(1, Math.max(0, scrollY / Math.max(1, storyStart)));
        const heroPose = narrow ? HERO_POSE_NARROW : HERO_POSE_WIDE;
        const sec2Pose = getStepPose(0, narrow);
        const pose = reduce
          ? blend < 0.5
            ? heroPose
            : sec2Pose
          : lerpPose(heroPose, sec2Pose, ease(blend));
        scrim.style.opacity = String(1 - ease(blend));
        stateEl.classList.toggle('state--hidden', blend >= 0.35);
        scene?.setStoryLayout(blend >= 0.35);
        scene?.setDriver({ mode: 'scrub', T: STORY_STEPS[0].tStart });
        scene?.setCamera(pose);
        updateChallengeUI(STORY_STEPS[0].tStart);
        return;
      }

      scrim.style.opacity = '0';
      scene?.setStoryLayout(true);

      let stepIndex = STORY_STEPS.length - 1;
      for (let i = 0; i < ranges.length; i++) {
        if (scrollY < ranges[i].end || i === ranges.length - 1) {
          stepIndex = i;
          break;
        }
      }

      const range = ranges[stepIndex];
      const p = Math.min(1, Math.max(0, (scrollY - range.start) / Math.max(1, range.end - range.start)));
      const { T, pose } = evaluateStep(stepIndex, p, narrow, reduce);
      stateEl.classList.toggle('state--hidden', stepIndex < 2);
      scene?.setDriver({ mode: 'scrub', T });
      scene?.setCamera(pose);
      updateChallengeUI(T);
    };

    const mountScene = async (): Promise<void> => {
      if (debugMode.kind === 'story') {
        await document.fonts.ready;
        if (cancelled) return;

        const stepIndex = debugMode.step - 2;
        const ranges = computeStepRanges(sectionRefs.current);
        const range = ranges[stepIndex];
        const targetScrollY = Math.round(range.start + debugMode.p * (range.end - range.start));
        window.scrollTo({ top: targetScrollY, left: 0, behavior: 'instant' });

        const narrow = stage.clientWidth < 760;
        const { T, pose } = evaluateStep(stepIndex, debugMode.p, narrow, false);
        scrim.style.transition = 'none';
        scrim.style.opacity = '0';
        stateEl.classList.add('state--static');
        stateEl.classList.toggle('state--hidden', stepIndex < 2);
        updateChallengeUI(T);

        const { createArkScene } = await import('../../scene/createArkScene');
        if (cancelled) return;

        const handle = createArkScene({
          canvas,
          stage,
          overlay: { tags: [t0, t1, t2], state: stateEl, word, meta, phase },
          initialDriver: { mode: 'scrub', T },
          initialCamera: pose,
          initialStoryLayout: true,
          staticFrame: true,
        });
        sceneRef.current = handle;
        return;
      }

      if (debugMode.kind === 'hero') {
        const { createArkScene } = await import('../../scene/createArkScene');
        if (cancelled) return;

        const handle = createArkScene({
          canvas,
          stage,
          overlay: { tags: [t0, t1, t2], state: stateEl, word, meta, phase },
          debugTime: debugMode.t,
        });
        sceneRef.current = handle;
        return;
      }

      // Interactive mode: load scroll choreography and three.js scene asynchronously after paint
      const [{ createArkScene }, gsapMod, stMod, lenisMod] = await Promise.all([
        import('../../scene/createArkScene'),
        import('gsap'),
        import('gsap/ScrollTrigger'),
        import('lenis'),
      ]);
      if (cancelled) return;

      const gsap = gsapMod.default;
      const ScrollTrigger = stMod.ScrollTrigger;
      const Lenis = lenisMod.default;
      gsap.registerPlugin(ScrollTrigger);

      const handle = createArkScene({
        canvas,
        stage,
        overlay: { tags: [t0, t1, t2], state: stateEl, word, meta, phase },
      });
      sceneRef.current = handle;

      let lenis: InstanceType<typeof Lenis> | null = null;
      let tickerCb: ((time: number) => void) | null = null;

      if (!reduce) {
        lenis = new Lenis({
          smoothWheel: true,
          syncTouch: false,
        });
        lenisRef.current = lenis;
        lenis.on('scroll', ScrollTrigger.update);
        tickerCb = (time: number) => {
          lenis?.raf(time * 1000);
        };
        gsap.ticker.add(tickerCb);
        gsap.ticker.lagSmoothing(0);
      }

      const trigger = ScrollTrigger.create({
        trigger: document.documentElement,
        start: 0,
        end: 'max',
        scrub: false,
        onUpdate: () => {
          syncFromScroll(sceneRef.current);
        },
        onRefresh: () => {
          syncFromScroll(sceneRef.current);
        },
      });

      const onResize = (): void => {
        ScrollTrigger.refresh();
      };
      window.addEventListener('resize', onResize);

      syncFromScroll(handle);

      disposeScroll = () => {
        window.removeEventListener('resize', onResize);
        trigger.kill();
        if (tickerCb) {
          gsap.ticker.remove(tickerCb);
        }
        lenis?.destroy();
        lenisRef.current = null;
      };
    };

    void mountScene();

    return () => {
      cancelled = true;
      disposeScroll?.();
      disposeScroll = null;
      if (sceneRef.current) {
        sceneRef.current.dispose();
        sceneRef.current = null;
      }
    };
  }, [debugMode]);

  const handleDemoClick = (event: MouseEvent<HTMLAnchorElement>) => {
    const target = document.getElementById('demo');
    if (!target) return;
    event.preventDefault();
    if (lenisRef.current) {
      lenisRef.current.scrollTo(target);
      return;
    }
    const reduce = window.matchMedia('(prefers-reduced-motion: reduce)').matches;
    target.scrollIntoView({ behavior: reduce ? 'auto' : 'smooth' });
  };

  return (
    <div className="landing">
      <div className="stage-wrap">
        <div className="stage" id="stage" ref={stageRef}>
          <canvas id="gl" aria-hidden="true" ref={canvasRef} />
          <div className="scrim" aria-hidden="true" ref={scrimRef} />
          <div className="frame" aria-hidden="true" />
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
        </div>
      </div>

      <main className="flow">
        <Hero onDemoClick={handleDemoClick} />
        <StorySections
          sectionRefs={sectionRefs}
          challengeFillRef={challengeFillRef}
          challengeTrackRef={challengeTrackRef}
          challengeLabelRef={challengeLabelRef}
          initialT={initialStoryT}
          revealImmediately={debugMode.kind === 'story'}
        />
        <TestnetSection />
      </main>
    </div>
  );
}
