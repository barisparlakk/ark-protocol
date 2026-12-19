import type { MouseEvent } from 'react';
import { TR } from '../../i18n/tr';

export interface HeroProps {
  onDemoClick?: (event: MouseEvent<HTMLAnchorElement>) => void;
}

export function Hero({ onDemoClick }: HeroProps) {
  return (
    <section className="hero" aria-labelledby="hero-title">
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
        <a className="btn primary small" href={TR.nav.cta.href} onClick={onDemoClick}>
          {TR.nav.cta.label}
        </a>
      </nav>
      <div className="panel">
        <h1 id="hero-title">
          {TR.hero.headingLine1}
          <br />
          {TR.hero.headingLine2}
        </h1>
        <div className="side">
          <p>{TR.hero.body}</p>
          <div className="actions">
            <a className="btn primary" id="run" href={TR.nav.cta.href} onClick={onDemoClick}>
              {TR.hero.primaryAction}
            </a>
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
