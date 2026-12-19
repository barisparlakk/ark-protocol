import { useEffect, useRef } from 'react';
import type { MutableRefObject, RefObject } from 'react';
import { TR } from '../../i18n/tr';
import { challengeWindow, finalizedTxShort } from '../../scene/scenario';
import { STORY_STEPS } from './storyConfig';

export interface StorySectionsProps {
  sectionRefs: MutableRefObject<Array<HTMLElement | null>>;
  challengeFillRef: RefObject<HTMLDivElement>;
  challengeTrackRef: RefObject<HTMLDivElement>;
  challengeLabelRef: RefObject<HTMLSpanElement>;
  initialT: number;
  revealImmediately: boolean;
}

const FINALIZED_TX = finalizedTxShort(0);

export function StorySections({
  sectionRefs,
  challengeFillRef,
  challengeTrackRef,
  challengeLabelRef,
  initialT,
  revealImmediately,
}: StorySectionsProps) {
  const cardRefs = useRef<Array<HTMLElement | null>>([]);
  const initialChallenge = challengeWindow(initialT);

  useEffect(() => {
    if (revealImmediately) {
      for (const card of cardRefs.current) {
        card?.classList.add('is-visible');
      }
      return;
    }

    const observer = new IntersectionObserver(
      (entries) => {
        for (const entry of entries) {
          if (entry.isIntersecting) {
            entry.target.classList.add('is-visible');
            observer.unobserve(entry.target);
          }
        }
      },
      { threshold: 0.12 },
    );

    for (const card of cardRefs.current) {
      if (card) observer.observe(card);
    }

    return () => {
      observer.disconnect();
    };
  }, [revealImmediately]);

  const cardClass = revealImmediately ? 'story-card is-visible is-static' : 'story-card';

  return (
    <div className="story" id="nasil">
      {/* Section 2: Kaynaklar imzalar */}
      <section
        className="story-step"
        id={STORY_STEPS[0].id}
        aria-labelledby="story-title-2"
        ref={(el) => {
          sectionRefs.current[0] = el;
        }}
      >
        <div className="story-sticky">
          <article
            className={cardClass}
            ref={(el) => {
              cardRefs.current[0] = el;
            }}
          >
            <p className="story-step-line">{TR.story.stepLabel(2, 5)}</p>
            <h2 className="story-title" id="story-title-2">
              {TR.story.step2.title}
            </h2>
            <p className="story-body">{TR.story.step2.body}</p>
            <dl className="story-dl">
              {TR.story.step2.rows.map((row) => (
                <div className="story-dl-row" key={row.label}>
                  <dt className={row.labelMono ? 'mono' : undefined}>{row.label}</dt>
                  <dd className={row.valueMono ? 'mono' : 'num'}>{row.value}</dd>
                </div>
              ))}
            </dl>
            <p className="story-note">{TR.story.step2.note}</p>
          </article>
        </div>
      </section>

      {/* Section 3: Politika tartar */}
      <section
        className="story-step"
        id={STORY_STEPS[1].id}
        aria-labelledby="story-title-3"
        ref={(el) => {
          sectionRefs.current[1] = el;
        }}
      >
        <div className="story-sticky">
          <article
            className={cardClass}
            ref={(el) => {
              cardRefs.current[1] = el;
            }}
          >
            <p className="story-step-line">{TR.story.stepLabel(3, 5)}</p>
            <h2 className="story-title" id="story-title-3">
              {TR.story.step3.title}
            </h2>
            <p className="story-body">{TR.story.step3.body}</p>
            <dl className="story-dl">
              {TR.story.step3.rows.map((row) => (
                <div className="story-dl-row" key={row.label}>
                  <dt>{row.label}</dt>
                  <dd className="num">{row.value}</dd>
                </div>
              ))}
            </dl>
            <p className="story-note">{TR.story.step3.note}</p>
          </article>
        </div>
      </section>

      {/* Section 4: İtiraz süresi */}
      <section
        className="story-step"
        id={STORY_STEPS[2].id}
        aria-labelledby="story-title-4"
        ref={(el) => {
          sectionRefs.current[2] = el;
        }}
      >
        <div className="story-sticky">
          <article
            className={cardClass}
            ref={(el) => {
              cardRefs.current[2] = el;
            }}
          >
            <p className="story-step-line">{TR.story.stepLabel(4, 5)}</p>
            <h2 className="story-title" id="story-title-4">
              {TR.story.step4.title}
            </h2>
            <p className="story-body">{TR.story.step4.body}</p>
            <div className="story-challenge">
              <span className="story-challenge-label" ref={challengeLabelRef}>
                {TR.story.step4.remaining(initialChallenge.remainingSeconds)}
              </span>
              <div
                className="story-progress-track"
                role="progressbar"
                aria-label={TR.story.step4.progressAriaLabel}
                aria-valuemin={0}
                aria-valuemax={100}
                aria-valuenow={Math.round(initialChallenge.frac * 100)}
                ref={challengeTrackRef}
              >
                <div
                  className="story-progress-fill"
                  ref={challengeFillRef}
                  style={{ transform: `scaleX(${initialChallenge.frac})` }}
                />
              </div>
            </div>
          </article>
        </div>
      </section>

      {/* Section 5: Kesinleşme */}
      <section
        className="story-step"
        id={STORY_STEPS[3].id}
        aria-labelledby="story-title-5"
        ref={(el) => {
          sectionRefs.current[3] = el;
        }}
      >
        <div className="story-sticky">
          <article
            className={cardClass}
            ref={(el) => {
              cardRefs.current[3] = el;
            }}
          >
            <p className="story-step-line">{TR.story.stepLabel(5, 5)}</p>
            <h2 className="story-title" id="story-title-5">
              {TR.story.step5.title}
            </h2>
            <p className="story-body">{TR.story.step5.body}</p>
            <dl className="story-dl">
              <div className="story-dl-row">
                <dt>{TR.story.step5.statusLabel}</dt>
                <dd className="off story-status-value">{TR.story.step5.statusValue}</dd>
              </div>
              <div className="story-dl-row">
                <dt>{TR.story.step5.versionLabel}</dt>
                <dd className="num">{TR.story.step5.versionValue}</dd>
              </div>
              <div className="story-dl-row">
                <dt>{TR.story.step5.txLabel}</dt>
                <dd className="mono">{FINALIZED_TX}</dd>
              </div>
            </dl>
            <p className="story-note">{TR.story.step5.note}</p>
          </article>
        </div>
      </section>
    </div>
  );
}
