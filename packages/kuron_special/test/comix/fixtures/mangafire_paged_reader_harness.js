// Node fixture harness for the MangaFire v2 paged reader.
// Driven by mangafire_paged_reader_test.dart: argv[2] is the generated
// WebView script (buildApiCaptureScript + mangaFireRenderedReaderJs),
// argv[3] is the scenario name (full | partial | stall | strip).
//
// The fake DOM models what the live mf24 bundle renders for a paged chapter:
//   div.reader.reader--paged
//     div.swiper.reader-swiper > div.swiper-wrapper
//       div.swiper-slide (one per page view, each holding up to two
//         img.reader-page__image with alt="Page N")
//       div.swiper-slide.reader-swiper__end (ending slide, never a page)
//   .reader-progress__segment[aria-label="Pages X-Y of N"] (page count)
//   button[aria-label="Next page"] (normal navigation)
// Later slides start empty (lazy, overscan-gated) and populate when the
// harness applies a recorded Next click. A virtual clock drives Date.now so
// throttle / stall timings are deterministic.
'use strict';
const fs = require('fs');

const scriptSrc = fs.readFileSync(process.argv[2], 'utf8');
const scenario = process.argv[3];

let __now = 1000000;
Date.now = () => __now;

function makeImg(src, alt) {
  return { getAttribute: (k) => (k === 'src' ? src : k === 'alt' ? alt : null) };
}

function makeSlide(entry, populate) {
  const slide = {
    // Lazy (overscan-gated) slides start empty; the harness populates them
    // when navigation activates them.
    _pages: entry.lazy ? [] : entry.pages ? entry.pages.slice() : [],
    _end: !!entry.end,
    _scrolled: false,
    classList: { contains: (c) => !!entry.end && c === 'reader-swiper__end' },
    querySelectorAll(sel) {
      if (sel.indexOf('reader-page__image') === -1) return [];
      if (this._end) return [];
      return this._pages.map((p) => makeImg(p.src, p.alt));
    },
    scrollIntoView() {
      this._scrolled = true;
    },
  };
  slide._populate = populate;
  return slide;
}

const FULL = [
  { pages: [{ src: 'https://cdn.example/p1.jpg', alt: 'Page 1' }, { src: 'https://cdn.example/p2.jpg', alt: 'Page 2' }] },
  { pages: [{ src: 'https://cdn.example/p3.jpg', alt: 'Page 3' }, { src: 'https://cdn.example/p4.jpg', alt: 'Page 4' }], lazy: true },
  { pages: [{ src: 'https://cdn.example/p5.jpg', alt: 'Page 5' }], lazy: true },
];

const SEG_RANGES = [[1, 2], [3, 4], [5, 5]];

function segStartForPage(page) {
  const hit = SEG_RANGES.find(([s, e]) => page >= s && page <= e);
  return hit ? hit[0] : null;
}

function buildWorld(
  slidesSpec,
  {
    withStrip = false,
    neverPopulateLast = false,
    neverPopulateAll = false,
    delayPages = [],
    delayVisits = 3,
  } = {},
) {
  const slides = slidesSpec.map((entry) => makeSlide(entry));
  const endSlide = makeSlide({ end: true });
  let activeIdx = 0;
  const world = {
    slides,
    endSlide,
    activeIdx,
    clicks: 0,
    arrowClicks: 0,
    segClicks: {},
    activeSegStart: 1,
    _visits: {},
  };
  const populate = (idx) => {
    if (neverPopulateAll) return;
    const spec = slidesSpec[idx];
    if (!spec || !spec.lazy) return;
    if (neverPopulateLast && idx === slidesSpec.length - 1) return;
    world._visits[idx] = (world._visits[idx] || 0) + 1;
    const ready = (spec.pages || []).filter(
      (p) => !delayPages.includes(p.alt) || world._visits[idx] >= delayVisits,
    );
    const slide = slides[idx];
    const have = new Set(slide._pages.map((p) => p.alt));
    for (const p of ready) {
      if (!have.has(p.alt)) slide._pages.push(p);
    }
  };
  populate(0);
  populate(1);
  // Scroll fallback also triggers the lazy load, like the live site.
  slides.forEach((slide, idx) => {
    slide.scrollIntoView = () => {
      slide._scrolled = true;
      populate(idx);
      populate(idx + 1);
    };
  });
  // Segment jump lands on the segment's first page (live onSelectPage).
  world.jumpToPage = (page, segStart) => {
    world.clicks += 1;
    const idx = slides.findIndex((slide, i) =>
      (slidesSpec[i].pages || []).some((p) => p.alt === `Page ${page}`),
    );
    if (idx >= 0) {
      activeIdx = idx;
      world.activeIdx = activeIdx;
      world.activeSegStart = segStart;
      populate(activeIdx);
      populate(activeIdx + 1);
    }
  };
  // Arrow-key fallback: advance one view.
  world.stepOnce = () => {
    world.clicks += 1;
    world.arrowClicks += 1;
    activeIdx = Math.min(activeIdx + 1, slides.length - 1);
    world.activeIdx = activeIdx;
    const firstAlt = (slidesSpec[activeIdx].pages || [])[0];
    const firstNum = firstAlt ? Number(/Page (\d+)/.exec(firstAlt.alt)[1]) : null;
    world.activeSegStart = firstNum == null ? world.activeSegStart : segStartForPage(firstNum);
    populate(activeIdx);
    populate(activeIdx + 1);
  };
  world.scrollSlide = (slide) => {
    const idx = slides.indexOf(slide);
    if (idx >= 0) {
      world.clicks += 1;
      populate(idx);
      slide._scrolled = true;
    }
  };
  return world;
}

// Progress segments tile the chapter in order, like the live reader.
function buildSegments(world, labels) {
  return labels.map((label) => {
    const start = Number(/(\d+)/.exec(label)[1]);
    return {
      getAttribute: (k) => {
        if (k === 'data-label') return label;
        if (k === 'aria-label') {
          return label.indexOf('–') === -1 && label.indexOf('-') === -1
            ? `Page ${label} of 5`
            : `Pages ${label} of 5`;
        }
        if (k === 'aria-current') {
          return world.activeSegStart === start ? 'page' : null;
        }
        return null;
      },
      click() {
        world.segClicks[label] = (world.segClicks[label] || 0) + 1;
        world.jumpToPage(start, start);
      },
    };
  });
}

function installGlobals(world, { withStrip = false, progressTotal = 5, segments = null } = {}) {
  const root = {
    querySelectorAll(sel) {
      if (sel.indexOf('swiper-slide') !== -1) return world.slides.concat([world.endSlide]);
      return [];
    },
    querySelector() {
      return null;
    },
  };
  global.KeyboardEvent = function (type, init) {
    this.type = type;
    this.key = init && init.key;
  };
  const strip = withStrip
    ? {
        querySelectorAll(sel) {
          if (sel.indexOf('reader-page') === -1) return [];
          return [0, 1].map((i) => ({
            dataset: { index: String(i) },
            querySelector: () => makeImg(`https://cdn.example/s${i}.jpg`, `Page ${i + 1}`),
          }));
        },
      }
    : null;
  global.window = global;
  global.location = new URL('https://mangafire.to/title/w1q37/chapter/607kn43');
  global.XMLHttpRequest = class {};
  global.document = {
    querySelector(sel) {
      if (sel.indexOf('reader-strip') !== -1) return strip;
      if (sel.indexOf('reader--paged') !== -1) return withStrip ? null : root;
      return null;
    },
    querySelectorAll(sel) {
      if (sel.indexOf('reader-progress__segment') !== -1) return segments || [];
      return [];
    },
    dispatchEvent(event) {
      if (event && event.key === 'ArrowRight') world.stepOnce();
      return true;
    },
  };
  return { root };
}

function runPolls({ polls, stepMs }) {
  let received;
  global.passP = (payload) => {
    received = JSON.parse(payload);
  };
  for (let i = 0; i < polls && !received; i++) {
    __now += stepMs;
    // eslint-disable-next-line no-eval
    eval(scriptSrc);
  }
  return received;
}

const SEGMENTS = ['1–2', '3–4', '5'];
// Two distinct numbered pages sharing one URL (reused blank/credit art).
const DUPURL = [
  { pages: [{ src: 'https://cdn.example/shared.jpg', alt: 'Page 1' }, { src: 'https://cdn.example/shared.jpg', alt: 'Page 2' }] },
  { pages: [{ src: 'https://cdn.example/p3.jpg', alt: 'Page 3' }, { src: 'https://cdn.example/p4.jpg', alt: 'Page 4' }], lazy: true },
  { pages: [{ src: 'https://cdn.example/p5.jpg', alt: 'Page 5' }], lazy: true },
];
let world;
let installOpts;
let polls = 30;
if (scenario === 'strip') {
  world = buildWorld([]);
  installOpts = { withStrip: true, progressTotal: 0, segments: [] };
  polls = 10;
} else if (scenario === 'partial') {
  world = buildWorld(FULL, { neverPopulateLast: true });
  installOpts = { segments: buildSegments(world, SEGMENTS) };
  polls = 10;
} else if (scenario === 'stall' || scenario === 'empty') {
  world = scenario === 'empty'
    ? buildWorld(FULL.map((entry) => ({ ...entry, lazy: true })), { neverPopulateAll: true })
    : buildWorld(FULL, { neverPopulateLast: true });
  installOpts = { segments: buildSegments(world, SEGMENTS) };
  polls = 70;
} else if (scenario === 'nokeys') {
  world = buildWorld(FULL);
  installOpts = { segments: [] };
} else if (scenario === 'dupurl') {
  world = buildWorld(DUPURL);
  installOpts = { segments: buildSegments(world, SEGMENTS) };
} else if (scenario === 'reclick') {
  // Page 4 renders only on the third visit: the script must step forward
  // with the arrow key instead of re-clicking the active segment.
  world = buildWorld(FULL, { delayPages: ['Page 4'], delayVisits: 3 });
  installOpts = { segments: buildSegments(world, SEGMENTS) };
} else {
  world = buildWorld(FULL);
  installOpts = { segments: buildSegments(world, SEGMENTS) };
}
global.__world = world;
installGlobals(world, installOpts);

const received = runPolls({ polls, stepMs: 500 });
console.log(JSON.stringify({
  captured: !!received,
  payload: received || null,
  clicks: world.clicks,
  arrowClicks: world.arrowClicks,
  segClicks: world.segClicks,
}));
