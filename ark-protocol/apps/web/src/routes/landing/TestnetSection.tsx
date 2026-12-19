import { useEffect, useRef, useState } from 'react';
import { DEPLOYMENT } from '../../data/deployment';
import { TR } from '../../i18n/tr';
import '../../styles/testnet.css';

export function TestnetSection() {
  const [copiedAddress, setCopiedAddress] = useState<string | null>(null);
  const timerRef = useRef<number | null>(null);

  useEffect(() => {
    return () => {
      if (timerRef.current !== null) {
        window.clearTimeout(timerRef.current);
      }
    };
  }, []);

  const handleCopy = async (address: string) => {
    try {
      await navigator.clipboard.writeText(address);
      setCopiedAddress(address);
      if (timerRef.current !== null) {
        window.clearTimeout(timerRef.current);
      }
      timerRef.current = window.setTimeout(() => {
        setCopiedAddress(null);
        timerRef.current = null;
      }, 1500);
    } catch {
      // Ignore clipboard permission errors
    }
  };

  return (
    <section className="testnet" id="demo" aria-labelledby="testnet-title">
      <div className="testnet-card">
        <p className="testnet-eyebrow">
          <span className="testnet-dot" aria-hidden="true" />
          {TR.testnet.eyebrow}
        </p>
        <h2 className="testnet-title" id="testnet-title">
          {TR.testnet.title}
        </h2>
        <p className="testnet-body">{TR.testnet.body}</p>

        <ul className="testnet-list">
          {DEPLOYMENT.contracts.map((contract) => {
            const isCopied = copiedAddress === contract.address;
            return (
              <li className="testnet-item" key={contract.name}>
                <div className="testnet-meta">
                  <span className="testnet-name">{contract.name}</span>
                  <code className="testnet-address">{contract.address}</code>
                </div>
                <div className="testnet-actions">
                  <button
                    type="button"
                    className={`testnet-btn${isCopied ? ' is-copied' : ''}`}
                    onClick={() => void handleCopy(contract.address)}
                  >
                    {isCopied ? TR.testnet.copied : TR.testnet.copy}
                  </button>
                  <a
                    className="testnet-btn"
                    href={`${DEPLOYMENT.explorer}/address/${contract.address}`}
                    target="_blank"
                    rel="noopener noreferrer"
                  >
                    {TR.testnet.openExplorer}
                  </a>
                </div>
              </li>
            );
          })}
        </ul>
      </div>
    </section>
  );
}
