// Created by Cory McCabe
// The adjacent wordmark provides the accessible name.
export function BrandMark({ size = 37 }: { size?: number }) {
  return (
    <img
      className="brand-mark"
      src="/followthrough-mark.png?v=sweep2"
      width={size}
      height={size}
      alt=""
    />
  );
}
