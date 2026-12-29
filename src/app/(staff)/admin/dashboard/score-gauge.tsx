"use client";

const tickCount = 48;

function coordinate(value: number) {
  return Math.round(value * 100) / 100;
}

export function ScoreGauge({ score }: { score: number }) {
  const filled = Math.round((score / 100) * tickCount);
  const ticks = Array.from({ length: tickCount }, (_, index) => {
    const angle = (index / tickCount) * Math.PI * 2 - Math.PI / 2;
    const active = index < filled;
    return {
      key: index,
      x1: coordinate(60 + Math.cos(angle) * 42),
      y1: coordinate(60 + Math.sin(angle) * 42),
      x2: coordinate(60 + Math.cos(angle) * 54),
      y2: coordinate(60 + Math.sin(angle) * 54),
      active,
    };
  });

  return (
    <svg
      viewBox="0 0 120 120"
      width="8rem"
      height="8rem"
      role="img"
      aria-label={`Customer score ${score}`}
    >
      {ticks.map((tick) => (
        <line
          key={tick.key}
          x1={tick.x1}
          y1={tick.y1}
          x2={tick.x2}
          y2={tick.y2}
          stroke={
            tick.active ? "var(--color-gauge-lime)" : "var(--color-border)"
          }
          strokeWidth="3"
          strokeLinecap="round"
        />
      ))}
      <text
        x="60"
        y="66"
        textAnchor="middle"
        fill="currentColor"
        fontSize="28"
        fontWeight="700"
      >
        {score}
      </text>
    </svg>
  );
}
