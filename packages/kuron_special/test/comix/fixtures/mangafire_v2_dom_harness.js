const fs = require('fs');
const vm = require('vm');

const [, , scriptPath, scenario] = process.argv;
if (!scriptPath || !scenario) {
  console.error('Usage: node mangafire_v2_dom_harness.js <script.js> <scenario>');
  process.exit(2);
}

const script = fs.readFileSync(scriptPath, 'utf8');

function makeElement(opts = {}) {
  const classes = new Set(opts.classes || []);
  const attrs = Object.assign({}, opts.attrs || {});
  return {
    textContent: opts.textContent || '',
    innerHTML: opts.innerHTML || '',
    disabled: Boolean(opts.disabled),
    href: attrs.href || '',
    classList: {
      contains: (c) => classes.has(c),
      add: (c) => classes.add(c),
      remove: (c) => classes.delete(c),
    },
    getAttribute: (k) => (k in attrs ? attrs[k] : null),
    querySelector: (sel) => (opts.qs && opts.qs(sel)) || null,
    querySelectorAll: (sel) => (opts.qsa && opts.qsa(sel)) || [],
    click: () => {
      if (typeof opts.onClick === 'function') opts.onClick();
    },
    dispatchEvent: (event) => {
      if (event && event.type === 'mousedown' && typeof opts.onMouseDown === 'function') {
        opts.onMouseDown(event);
      }
      return true;
    },
  };
}

let captured = false;
let capturedPayload = null;
let volumeTabClicks = 0;
let nextPageClicks = 0;
let optionClickCalls = 0;
const mousedownEvents = [];
let currentPage = 1;
let activeTab = 'Chapters';
let currentTick = 0;
let langDropdownOpen = false;
let selectedLanguageLabel = 'All languages';

function buildScenarioDom() {
  if (scenario === 'detail_dom' || scenario === 'detail_dom_no_volumes') {
    const heroLinks = [
      makeElement({
        textContent: 'Author A',
        attrs: { href: '/browse?authors_in[]=42' },
      }),
    ];
    const genreLinks = [
      makeElement({
        textContent: 'Romance',
        attrs: { href: '/browse?genres_in[]=26' },
      }),
      makeElement({
        textContent: 'Ecchi',
        attrs: { href: '/browse?genres_in[]=7' },
      }),
      makeElement({
        textContent: 'Romance',
        attrs: { href: '/browse?genres_in%5B%5D=26' },
      }),
    ];
    const tabs = [
      makeElement({
        textContent: 'Chapters',
        classes: ['section-tabs__item', 'section-tabs__item--active'],
        attrs: { 'aria-selected': 'true' },
      }),
      ...(scenario === 'detail_dom'
        ? [
            makeElement({
              textContent: 'Volumes',
              classes: ['section-tabs__item'],
              attrs: { 'aria-selected': 'false' },
            }),
          ]
        : []),
    ];
    const flags = [
      makeElement({ attrs: { src: 'https://mangafire.to/flags/gb.png' } }),
      makeElement({ attrs: { src: 'https://mangafire.to/flags/jp.png' } }),
      makeElement({ attrs: { src: 'https://mangafire.to/flags/us.png' } }),
      makeElement({ attrs: { src: 'https://flagcdn.com/w40/mx.png' } }),
    ];
    const langBtn = makeElement({
      attrs: {
        'aria-label': 'Language: ' + selectedLanguageLabel,
        'aria-expanded': langDropdownOpen ? 'true' : 'false',
      },
      onClick: () => {
        langDropdownOpen = !langDropdownOpen;
      },
    });
    const langOptions = langDropdownOpen
      ? [
          makeElement({
            textContent: 'All languages',
            attrs: { role: 'option' },
          }),
          makeElement({
            textContent: 'English',
            attrs: { role: 'option' },
            qs: (s) => (s === 'img.flag' ? flags[0] : null),
          }),
          makeElement({
            textContent: 'Japanese',
            attrs: { role: 'option' },
            qs: (s) => (s === 'img.flag' ? flags[1] : null),
          }),
          makeElement({
            textContent: 'Spanish (LATAM)',
            attrs: { role: 'option' },
            qs: (s) => (s === 'img.flag' ? flags[3] : null),
          }),
        ]
      : [];
    const hero = makeElement({
      qs: (sel) => {
        if (sel === 'h1.hero__title') return makeElement({ textContent: "The Honor Student's Secret Job" });
        if (sel === 'img.hero__img') return makeElement({ attrs: { src: 'https://cdn.example/cover.jpg' } });
        return null;
      },
      qsa: (sel) => {
        if (sel === 'a[href*="authors_in"]') return heroLinks;
        return [];
      },
    });
    return {
      location: {
        origin: 'https://mangafire.to',
        pathname: '/title/w1q37-the-honor-student',
      },
      querySelector: (sel) => {
        if (sel === 'main .hero, .hero') return hero;
        if (sel === '.synopsis__text') return makeElement({ innerHTML: '<p>Synopsis</p>' });
        if (sel === '.chapters__list' && currentTick >= 3) return makeElement({});
        if (sel === 'button[aria-label^="Language:"]' && currentTick >= 3) return langBtn;
        return null;
      },
      querySelectorAll: (sel) => {
        if (sel === 'a[href*="genres_in"]') return genreLinks;
        if (sel === '.section-tabs__item') return currentTick >= 3 ? tabs : [];
        if (sel === '[role="listbox"] [role="option"]') return langOptions;
        if (sel.includes('img.flag')) return currentTick >= 3 ? flags : [];
        return [];
      },
    };
  }

  if (scenario === 'chapter_pagination_past_5') {
    function pageButtons() {
      const visible = currentPage <= 3 ? [1, 2, 3, 4, 5] : [2, 3, 4, 5, 6];
      return visible.map((n) =>
        makeElement({
          textContent: String(n),
          classes: n === currentPage ? ['pagination__page', 'control--primary'] : ['pagination__page'],
          onClick: () => {
            currentPage = n;
          },
        })
      );
    }
    const nextBtn = makeElement({
      attrs: { 'aria-label': 'Next page' },
      onClick: () => {
        nextPageClicks++;
        if (currentPage < 6) currentPage++;
      },
    });
    const listEl = makeElement({
      qsa: (sel) => {
        if (sel === 'a.chapter__num[href]') {
          return [
            makeElement({
              attrs: { href: 'https://mangafire.to/title/dkw-one-piece/chapter/ch_p' + currentPage },
              qs: (s) => {
                if (s === '.chapter__label') return makeElement({ textContent: 'Chapter ' + (1000 - currentPage) });
                if (s === '.chapter__name') return makeElement({ textContent: 'Direct Confrontation…!?' });
                if (s === 'img.flag') return makeElement({ attrs: { src: '/flags/mx.png' } });
                return null;
              },
            }),
          ];
        }
        return [];
      },
    });
    return {
      location: { origin: 'https://mangafire.to', pathname: '/title/dkw-one-piece' },
      querySelector: (sel) => {
        if (sel === '.chapters__list') return listEl;
        if (sel === '.chapters .pagination__page.control--primary') {
          return pageButtons().find((b) => b.classList.contains('control--primary')) || null;
        }
        if (sel.includes('button[aria-label="Next page"]')) return nextBtn;
        return null;
      },
      querySelectorAll: (sel) => {
        if (sel.includes('.chapters button.pagination__page')) return pageButtons();
        return [];
      },
    };
  }

  if (scenario === 'volumes_tab_and_dom') {
    function tabs() {
      return [
        makeElement({
          textContent: 'Chapters',
          classes: activeTab === 'Chapters'
            ? ['section-tabs__item', 'section-tabs__item--active']
            : ['section-tabs__item'],
          attrs: { 'aria-selected': activeTab === 'Chapters' ? 'true' : 'false' },
          onClick: () => {
            activeTab = 'Chapters';
          },
        }),
        makeElement({
          textContent: 'Volumes',
          classes: activeTab === 'Volumes'
            ? ['section-tabs__item', 'section-tabs__item--active']
            : ['section-tabs__item'],
          attrs: { 'aria-selected': activeTab === 'Volumes' ? 'true' : 'false' },
          onClick: () => {
            volumeTabClicks++;
            activeTab = 'Volumes';
          },
        }),
      ];
    }
    function volumeButtons() {
      if (activeTab !== 'Volumes') return [];
      return [1, 2].map((n) =>
        makeElement({
          textContent: String(n),
          classes: n === currentPage ? ['pagination__page', 'control--primary'] : ['pagination__page'],
          onClick: () => {
            currentPage = n;
          },
        })
      );
    }
    function volumeCards() {
      if (activeTab !== 'Volumes') return [];
      const id = currentPage === 2 ? 'abc123' : 'eok4n4';
      const num = currentPage === 2 ? 87 : 116;
      return [
        makeElement({
          textContent: 'Vol ' + num,
          attrs: { href: 'https://mangafire.to/title/dkw-one-piece/volume/' + id },
          qs: (s) => {
            if (s === 'img.flag') return makeElement({ attrs: { src: '/flags/gb.png' } });
            return null;
          },
        }),
      ];
    }
    return {
      location: { origin: 'https://mangafire.to', pathname: '/title/dkw-one-piece' },
      querySelector: (sel) => {
        if (sel.includes('.pagination__page.control--primary')) {
          return volumeButtons().find((b) => b.classList.contains('control--primary')) || null;
        }
        return null;
      },
      querySelectorAll: (sel) => {
        if (sel === '.section-tabs__item') return tabs();
        if (sel.includes('button.pagination__page')) return volumeButtons();
        if (sel.includes('volume-card')) return volumeCards();
        return [];
      },
    };
  }

  if (scenario === 'volumes_lang_switch') {
    selectedLanguageLabel = currentTick === 0 ? 'English' : selectedLanguageLabel;
    const langBtn = {
      textContent: '',
      classList: { contains: () => false, add: () => {}, remove: () => {} },
      closest: () => null,
      getAttribute: (k) => {
        if (k === 'aria-label') return 'Language: ' + selectedLanguageLabel;
        if (k === 'aria-expanded') return langDropdownOpen ? 'true' : 'false';
        return null;
      },
      querySelector: () => null,
      querySelectorAll: () => [],
      click: () => {
        langDropdownOpen = !langDropdownOpen;
      },
    };
    function tabs() {
      return [
        makeElement({
          textContent: 'Chapters',
          classes: activeTab === 'Chapters'
            ? ['section-tabs__item', 'section-tabs__item--active']
            : ['section-tabs__item'],
          attrs: { 'aria-selected': activeTab === 'Chapters' ? 'true' : 'false' },
          onClick: () => {
            activeTab = 'Chapters';
          },
        }),
        makeElement({
          textContent: 'Volumes',
          classes: activeTab === 'Volumes'
            ? ['section-tabs__item', 'section-tabs__item--active']
            : ['section-tabs__item'],
          attrs: { 'aria-selected': activeTab === 'Volumes' ? 'true' : 'false' },
          onClick: () => {
            volumeTabClicks++;
            activeTab = 'Volumes';
          },
        }),
      ];
    }
    function langOptions() {
      return langDropdownOpen
        ? [
            makeElement({
              textContent: 'English',
              classes: ['dropdown__option'],
              qs: (s) =>
                s === 'img.flag'
                  ? makeElement({ attrs: { src: 'https://flagcdn.com/w40/gb.png' } })
                  : null,
              onClick: () => {
                optionClickCalls++;
              },
              onMouseDown: (e) => {
                mousedownEvents.push({
                  text: 'English',
                  bubbles: e.bubbles,
                  cancelable: e.cancelable,
                });
                selectedLanguageLabel = 'English';
                langDropdownOpen = false;
              },
            }),
            makeElement({
              textContent: 'Spanish (LATAM)',
              classes: ['dropdown__option'],
              qs: (s) =>
                s === 'img.flag'
                  ? makeElement({ attrs: { src: 'https://flagcdn.com/w40/mx.png' } })
                  : null,
              onClick: () => {
                optionClickCalls++;
              },
              onMouseDown: (e) => {
                mousedownEvents.push({
                  text: 'Spanish (LATAM)',
                  bubbles: e.bubbles,
                  cancelable: e.cancelable,
                });
                selectedLanguageLabel = 'Spanish (LATAM)';
                langDropdownOpen = false;
              },
            }),
          ]
        : [];
    }
    function volumeCards() {
      if (activeTab !== 'Volumes') return [];
      const isLatam = selectedLanguageLabel === 'Spanish (LATAM)';
      return [
        makeElement({
          textContent: isLatam ? 'Vol 6' : 'Vol 99',
          attrs: {
            href:
              'https://mangafire.to/title/w1q37/volume/' +
              (isLatam ? '66vrv' : 'wrong_en'),
          },
        }),
      ];
    }
    return {
      location: { origin: 'https://mangafire.to', pathname: '/title/w1q37' },
      querySelector: (sel) => {
        if (sel === 'button[aria-label^="Language:"]') return langBtn;
        return null;
      },
      querySelectorAll: (sel) => {
        if (sel === '.section-tabs__item') return tabs();
        if (sel.includes('.dropdown__option')) return langOptions();
        if (sel.includes('volume-card')) return volumeCards();
        return [];
      },
    };
  }

  if (scenario === 'volumes_lang_never_changes') {
    selectedLanguageLabel = 'English';
    const langBtn = makeElement({
      attrs: { 'aria-label': 'Language: English', 'aria-expanded': 'false' },
    });
    return {
      location: { origin: 'https://mangafire.to', pathname: '/title/w1q37' },
      querySelector: (sel) => {
        if (sel === 'button[aria-label^="Language:"]') return langBtn;
        return null;
      },
      querySelectorAll: (sel) => {
        if (sel.includes('volume-card')) {
          return [
            makeElement({
              textContent: 'Vol 6',
              attrs: { href: 'https://mangafire.to/title/w1q37/volume/wrong_en' },
            }),
          ];
        }
        return [];
      },
    };
  }

  if (scenario === 'browse_dom_pagination') {
    const cards = [
      makeElement({
        attrs: { href: 'https://mangafire.to/title/dkw-one-piece' },
        qs: (s) => {
          if (s === '.manga-row__title') return makeElement({ textContent: 'One Piece' });
          if (s === 'img.manga-row__thumb') return makeElement({ attrs: { src: 'https://cdn.example/op.jpg' } });
          return null;
        },
      }),
    ];
    const pageButtons = [1, 2, 3, 4, 5].map((n) =>
      makeElement({
        textContent: String(n),
        classes: n === 2 ? ['pagination__page', 'control--primary'] : ['pagination__page'],
        attrs: n === 2 ? { 'aria-current': 'page' } : {},
      })
    );
    const nextBtn = makeElement({ disabled: false });
    return {
      location: { origin: 'https://mangafire.to', pathname: '/browse' },
      querySelector: (sel) => {
        if (sel.includes('pagination__page[aria-current="page"]')) return pageButtons[1];
        if (sel === 'main button[aria-label="Next page"]') return nextBtn;
        return null;
      },
      querySelectorAll: (sel) => {
        if (sel === 'main .manga-list a.manga-row[href]') return cards;
        if (sel === 'main .pagination__page') return pageButtons;
        return [];
      },
    };
  }

  throw new Error('Unknown scenario: ' + scenario);
}

const dom = buildScenarioDom();
const intervals = [];
const windowObj = {
  location: dom.location,
  fetch: () => Promise.reject(new Error('offline')),
  XMLHttpRequest: function () {},
  passPayload: (raw) => {
    captured = true;
    capturedPayload = JSON.parse(raw);
  },
};
windowObj.XMLHttpRequest.prototype = { open: () => {}, send: () => {} };

const sandbox = {
  window: windowObj,
  document: dom,
  location: dom.location,
  XMLHttpRequest: windowObj.XMLHttpRequest,
  MouseEvent: function (type, init) {
    this.type = type;
    Object.assign(this, init);
  },
  URL,
  setInterval: (fn, ms) => {
    const id = intervals.length + 1;
    intervals.push({ id, fn, cleared: false });
    return id;
  },
  clearInterval: (id) => {
    const entry = intervals.find((x) => x.id === id);
    if (entry) entry.cleared = true;
  },
  console,
};

vm.createContext(sandbox);

for (let tick = 0; tick < 25 && !captured; tick++) {
  currentTick = tick;
  vm.runInContext(script, sandbox);
  for (const it of intervals) {
    if (!it.cleared) it.fn();
  }
}

console.log(
  JSON.stringify({
    captured,
    payload: capturedPayload,
    volumeTabClicks,
    nextPageClicks,
    optionClickCalls,
    mousedownEvents,
    currentPage,
    activeTab,
    selectedLanguageLabel,
  })
);
