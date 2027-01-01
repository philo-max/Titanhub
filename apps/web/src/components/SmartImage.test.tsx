import React from 'react';
import { renderToStaticMarkup } from 'react-dom/server';
import { describe, expect, it } from 'vitest';
import SmartImage from './SmartImage';

describe('SmartImage plain-img fallback', () => {
  it('fills its container when fill is set and the host is not optimized', () => {
    const html = renderToStaticMarkup(
      <SmartImage src="https://cdn.example.net/cover.jpg" alt="cover" fill sizes="96px" className="object-cover" />,
    );
    expect(html).toContain('<img');
    expect(html).toContain('absolute inset-0');
    expect(html).toContain('h-full w-full');
    expect(html).toContain('object-cover');
  });

  it('does not force fill positioning without the fill prop', () => {
    const html = renderToStaticMarkup(
      <SmartImage src="https://cdn.example.net/cover.jpg" alt="cover" width={96} height={128} />,
    );
    expect(html).toContain('<img');
    expect(html).not.toContain('absolute inset-0');
  });
});
