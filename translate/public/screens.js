// Vivid's own screens, redrawn in HTML and filled with the real translations.
//
// Each screen's `build` gets a small kit:
//   e('div.class', ...children)  an element; null children are skipped
//   t(key, {args, count, file})  a piece of Vivid's text that can be fixed in
//                                place, looked up by its catalog key. It is
//                                null when the key is gone, so the rest of the
//                                screen still draws. `args` fill in what the
//                                app would (a name, a number) for the preview
//                                only; {key: '…'} fills in another translation.
//                                `count` picks the plural form.
//   img(name)                    artwork from /media
//   icon(name)                   a line icon
// Plain strings are text from a media server (titles, overviews, row names),
// which isn't Vivid's to translate, so it can't be chosen.

const statusBar = ({e, icon}) => e('div.sb', e('span.sb-time', '9:41'), e('span.sb-island'), e('span.sb-icons', icon('signal'), icon('wifi'), icon('battery')));

// A row that only exists when its label does.
const row = (e, label, ...rest) => label && e('div.set-row', e('span.set-label', label), ...rest);
const toggle = (kit, key, on = true) => row(kit.e, kit.t(key), kit.e(`span.switch${on ? '.is-on' : ''}`));
const value = (kit, key, shown) => row(kit.e, kit.t(key), kit.e('span.set-value', shown, kit.icon('chevron')));
const group = ({e, t}, heading, rows, footer) => {
  const shown = rows.filter(Boolean);
  if (!shown.length) return null;
  return e('section.set-group', heading && e('h3.set-head', t(heading)), e('div.set-panel', ...shown), footer && e('p.set-foot', t(footer)));
};

// A switch with a line of explanation under its name, and a row that opens a menu.
const explained = (kit, key, about, on = true) => { const label = kit.t(key); return label && kit.e('div.set-row.set-row-tall', kit.e('span.set-label', label, kit.e('small', kit.t(about))), kit.e(`span.switch${on ? '.is-on' : ''}`)); };
const menu = (kit, key, shown, dim) => { const label = kit.t(key); return label && kit.e(`div.set-row.set-row-big${dim ? '.is-dim' : ''}`, kit.e('span.set-label', label), kit.e('span.set-value', shown, kit.icon('updown'))); };
const big = (kit, key, on = true) => { const label = kit.t(key); return label && kit.e('div.set-row.set-row-big', kit.e('span.set-label', label), kit.e(`span.switch${on ? '.is-on' : ''}`)); };
const foot = (kit, ...parts) => { const shown = parts.filter(Boolean); return shown.length ? kit.e('p.set-foot', shown.flatMap((part, index) => index ? [' ', part] : [part])) : null; };
const panel = (kit, heading, rows, footer) => { const shown = rows.filter(Boolean); return shown.length ? kit.e('section.set-group', heading && kit.e('h3.set-head', kit.t(heading)), kit.e('div.set-panel', ...shown), footer) : null; };

const poster = ({e, img}, name, title, sub) => e('div.poster', img(`poster-${name}`), title && e('span.poster-title', title), sub && e('span.poster-sub', sub));

function home(kit) {
  const {e, t, img, icon} = kit;
  const card = (still, minutes, progress, title, sub) => e('div.cw',
    e('div.cw-art', img(`still-${still}`), e('span.cw-play', icon('play')), e('span.cw-time', t('%lldm', {args: [minutes]})), e(`span.cw-bar.p${progress}`)),
    e('span.cw-title', title), e('span.cw-sub', sub));
  return e('div.app.app-home',
    e('div.scroll',
      e('div.hero', img('backdrop-dune'), statusBar(kit),
        e('div.hero-copy',
          e('span.hero-title', 'DUNE', e('small', 'PART TWO')),
          e('div.chips', e('span.chip', '2024'), e('span.chip', 'Science Fiction'), e('span.chip', 'Adventure')),
          e('div.chips', e('span.chip.chip-rating', 'PG-13')),
          e('div.dots', e('i'), e('i'), e('i.is-on'), e('i'), e('i'), e('i'), e('i')))),
      e('h2.rail-title', t('Continue Watching')),
      e('div.rail',
        card('sinners', 75, 45, 'Sinners', '2025'),
        card('penguin', 31, 40, 'The Penguin', e('span', t('S%@ E%@', {args: ['1', '6']}), ' · Gold Summit')),
        card('lastofus', 42, 25, 'The Last of Us', e('span', t('S%@ E%@', {args: ['2', '3']}), ' · The Path'))),
      e('h2.rail-title', 'Featured'),
      e('div.rail', poster(kit, 'dune', 'Dune: Part Two'), poster(kit, 'penguin', 'The Penguin'), poster(kit, 'jurassic', 'Jurassic World Rebirth'), poster(kit, 'boys', 'The Boys')),
      e('h2.rail-title', t('Latest %@', {args: [{key: 'Movies'}]})),
      e('div.rail', poster(kit, 'superman', 'Superman'), poster(kit, 'f1', 'F1'), poster(kit, 'verity', 'Verity'), poster(kit, 'jurassic', 'Jurassic World Rebirth')),
      e('h2.rail-title', t('Collections')),
      e('div.rail',
        poster(kit, 'dune', 'Dune Collection', t('%lld titles', {count: 2})),
        poster(kit, 'jurassic', 'Jurassic Park Collection', t('%lld titles', {count: 7})),
        poster(kit, 'superman', 'Superman Collection', t('%lld titles', {count: 1}))),
      e('h2.rail-title', t('Studios & Networks')),
      e('div.rail.rail-last', e('div.studio', 'A24'), e('div.studio', 'HBO'), e('div.studio', 'Legendary'))),
    e('div.tabbar', e('span', icon('search')), e('i'), e('span.is-on', icon('house'))));
}

function title(kit) {
  const {e, t, img, icon} = kit;
  const action = (name, key) => { const label = t(key); return label && e('div.act', e('span.act-icon', icon(name)), e('span.act-label', label)); };
  const person = (initials, name, role) => e('div.person', e('span.person-face', initials), e('span.person-name', name), e('span.person-role', role));
  return e('div.app.app-title',
    e('div.scroll',
      e('div.hero.hero-tall', img('backdrop-dune'), statusBar(kit), e('span.close', icon('xmark')),
        e('div.hero-copy',
          e('span.hero-title', 'DUNE', e('small', 'PART TWO')),
          e('div.chips', e('span.chip', '2024'), e('span.chip', t('%lldh %lldm', {args: [2, 47]})), e('span.chip', 'Science Fiction')),
          e('div.chips', e('span.chip', 'Adventure')),
          e('div.chips', e('span.chip.chip-rating', 'PG-13'), e('span.score', '8.1')))),
      e('div.page',
        e('div.play', icon('playfill'), t('Play')),
        e('div.acts', action('heart', 'Favourite'), action('bookmark', 'Watchlist'), action('check', 'Watched'), action('download', 'Download'), action('more', 'More')),
        e('p.overview', 'Follow the mythic journey of Paul Atreides as he unites with Chani and the Fremen while on a path of revenge against the conspirators who destroyed his family.'),
        e('p.credit', t('Directed by %@', {args: ['Denis Villeneuve']})),
        e('p.credit', t('Starring %@', {args: ['Timothée Chalamet, Zendaya, Rebecca Ferguson']})),
        e('div.selectors',
          e('div.selector', icon('film'), e('span', '4K · DV P8.1')),
          e('div.selector', icon('speaker'), e('span', 'TrueHD 7.1')),
          e('div.selector', icon('captions'), e('span', t('Auto: %@', {args: [{key: 'Off'}]})))),
        e('h2.section', t('Cast & Crew')),
        e('div.rail.rail-in', person('TC', 'Timothée Chalamet', 'Paul Atreides'), person('Z', 'Zendaya', 'Chani'), person('RF', 'Rebecca Ferguson', 'Lady Jessica'), person('DV', 'Denis Villeneuve', t('Director'))),
        e('h2.section', t('Trailers')),
        e('div.rail.rail-in',
          e('div.trailer', e('div.cw-art', img('frame-dune'), e('span.cw-play', icon('play'))), e('span.cw-title', 'Official Trailer 3'), e('span.cw-sub', t('Trailer'))),
          e('div.trailer', e('div.cw-art', img('still-oppenheimer'), e('span.cw-play', icon('play'))), e('span.cw-title', 'Sandworm Riding'), e('span.cw-sub', t('Behind the Scenes')))),
        e('h2.section', t('More Like This')),
        e('div.rail.rail-in.rail-last', poster(kit, 'jurassic'), poster(kit, 'superman'), poster(kit, 'f1'), poster(kit, 'boys')))));
}

function player(kit) {
  const {e, t, img, icon} = kit;
  const track = (name, {on, pill} = {}) => name && e(`div.track${on ? '.is-on' : ''}`, e('span.track-name', name), pill && e('span.track-pill', pill), on && icon('tick'));
  const link = key => { const label = t(key); return label && e('div.track.track-link', label); };
  return e('div.app.app-player',
    statusBar(kit),
    e('div.player-top', e('span.close', icon('xmark')), e('span.player-title', 'Dune: Part Two'), e('span.close', icon('airplay'))),
    e('div.video', img('frame-dune'),
      e('span.skip-pill', t('Skip Intro')),
      e('div.transport', icon('back10'), e('span.transport-main', icon('pause')), icon('forward10'))),
    e('div.timeline', e('span.timeline-bar'), e('div.timeline-times', e('span', '1:02:03'), e('span', t('%@ left', {args: ['1:44:57']})))),
    e('div.deck', icon('gauge'), icon('speaker'), e('span.is-on', icon('captions')), icon('list'), icon('more')),
    e('div.popover',
      e('div.popover-head', e('strong', t('Subtitles')), e('span', t('Available subtitle tracks'))),
      e('div.popover-list',
        e('div.track.track-delay', e('span.track-name', t('Subtitle Delay')), e('span.stepper', icon('minus'), e('b', t('%lld ms', {args: [0]})), icon('plus'))),
        link('Find on OpenSubtitles'),
        link('Translate Subtitles'),
        track(t('Off')),
        track('English'),
        track(t('%@ (SDH)', {args: ['English']})),
        track('Nederlands', {on: true}),
        track(t('%@ (Forced)', {args: ['Nederlands']}), {pill: t('External')}),
        e('div.track.track-more', e('span.track-name', t('Secondary Subtitles')), icon('chevron')),
        link('Remember for this series'))));
}

function settings(kit) {
  const {e, t, img, icon} = kit;
  const mine = () => t('Applies to %@ on this %@.', {args: ['blur', 'iPhone']});
  const everyone = () => t('Applies to every profile on this %@.', {args: ['iPhone']});
  const reset = t('Reset Playback Settings');
  return e('div.app.app-settings',
    e('div.scroll',
      e('div.set-stage', img('backdrop-dune'), statusBar(kit), e('span.close', icon('back')),
        e('p.set-stage-line', e('strong', t('Auto')), e('span', t('Plays the original when your network allows')))),
      e('h1.set-title', t('Playback')),
      panel(kit, 'Streaming', [value(kit, 'Quality', t('Auto')), big(kit, 'Background Playback')], foot(kit, t('Vivid manages buffering automatically.'), mine())),
      panel(kit, 'Connection', [explained(kit, 'Direct Connections', 'Play over a direct connection when your Silo server allows it. Turn off to always use the normal connection.')], foot(kit, everyone())),
      panel(kit, 'Audio', [
        value(kit, 'Audio Language', t('No preference')),
        explained(kit, 'Volume Boost', 'Play louder than Vivid’s standard volume.', false),
        menu(kit, 'Boost Level', t('%lld%%', {args: [150]}), true),
        explained(kit, 'Enhanced Dialogue', 'Lower music and effects so voices are easier to hear.', false),
        explained(kit, 'Night Mode', 'Turn loud sounds down and quiet sounds up.', false),
      ], foot(kit, t('While Volume Boost, Enhanced Dialogue or Night Mode is on, Dolby Atmos plays as standard surround sound.'), mine())),
      panel(kit, 'Theme Music', [big(kit, 'Play Theme Music'), row(e, t('Volume'), e('span.slider', e('i')))], foot(kit, t('Theme songs come from your server and stop when a video starts.'), mine())),
      panel(kit, 'Episodes', [
        big(kit, 'Auto-Play Next Episode'),
        menu(kit, 'Still Watching', t('Off')),
        menu(kit, 'Show Next Up', t('30 seconds before end')),
        big(kit, 'Auto-Skip Intros'),
        big(kit, 'Auto-Skip Recaps'),
        big(kit, 'Auto-Skip Credits', false),
        big(kit, 'Hide Episode Spoilers', false),
      ], foot(kit, mine())),
      panel(kit, 'Skip Times', [big(kit, 'Intro & Credit Skipper')], foot(kit, mine())),
      reset && e('section.set-group', e('div.set-panel', e('div.set-row.set-danger', reset)))));
}

function downloads(kit) {
  const {e, t, img, icon} = kit;
  const head = (label, count, extra) => label && e('div.dl-head', e('span', label), count != null && e('b', String(count)), extra && e('span.dl-head-action', extra));
  const item = (art, name, sub, status, progress) => e('div.dl',
    img(`poster-${art}`),
    e('div.dl-body', e('span.dl-title', name), sub && e('span.dl-sub', sub), progress != null && e(`span.dl-bar.p${progress}`), e('span.dl-status', status)),
    e('span.dl-control', icon(progress == null ? 'chevron' : 'pausesmall')));
  const dot = ' · ';
  return e('div.app.app-downloads',
    statusBar(kit),
    e('div.scroll',
      e('div.dl-nav', e('span.dl-select', t('Select'))),
      e('h1.dl-title', t('Downloads')),
      e('div.dl-free', e('div', e('strong', t('Free up %@', {args: ['12.4 GB']})), e('span', t("%lld items you've finished", {count: 6}))), e('span.dl-review', t('Review'))),
      head(t('IN PROGRESS'), 3, t('Cancel All')),
      item('penguin', 'The Penguin', e('span', t('S%@ E%@', {args: ['1', '7']}), ' · Top Hat'), e('span', t('%@ of %@', {args: ['1.2 GB', '4 GB']}), dot, t('%@/s', {args: ['12 MB']}), dot, t('%lld min left', {args: [8]})), 30),
      item('f1', 'F1', '2025', t('Paused · %@ · %@', {args: ['42%', '2.1 GB']}), 40),
      item('superman', 'Superman', '2025', t('Queued'), 0),
      head(t('Monitoring'), 1),
      item('severance', 'Severance', e('span', t('%lld episodes', {count: 10}), dot, t('%lld seasons', {count: 2})), t('New Episodes Only')),
      head(t('Needs Attention'), 1),
      item('boys', 'The Boys', e('span', t('S%@ E%@', {args: ['4', '2']}), ' · Life Among the Septics'), e('span.dl-failed', t('Download failed'))),
      head(t('Movies'), 2),
      item('dune', 'Dune: Part Two', '2024', t('Watched · %@', {args: ['6.8 GB']})),
      item('jurassic', 'Jurassic World Rebirth', '2025', '5.1 GB')),
    e('div.tabbar', e('span', icon('search')), e('i'), e('span', icon('house'))));
}

function television(kit) {
  const {e, t, img, icon} = kit;
  return e('div.app.app-tv',
    img('frame-dune', 'tv-backdrop'),
    e('span.tv-logo', 'DUNE', e('small', 'PART TWO')),
    e('div.tv-detail',
      img('poster-dune', 'tv-poster'),
      e('div.tv-copy',
        e('p.tv-kind', e('strong', t('Movie')), ' · Science Fiction · Adventure', e('span.chip.chip-rating', 'PG-13')),
        e('p.tv-overview', 'Follow the mythic journey of Paul Atreides as he unites with Chani and the Fremen while on a path of revenge against the conspirators who destroyed his family.'),
        e('p.tv-credit', t('Directed by %@', {args: ['Denis Villeneuve']})),
        e('p.tv-meta', '2024 · ', t('%lldh %lldm', {args: [2, 47]}), e('span.badge.badge-fill', '4K'), e('span.badge', 'DV P8.1'), e('span.badge', 'ATMOS')),
        e('div.tv-actions', e('span.tv-play', icon('playfill'), t('Play')), e('span.tv-round', icon('speaker')), e('span.tv-round', icon('captions')), e('span.tv-round', icon('bookmark')), e('span.tv-round', icon('more'))))));
}

function series(kit) {
  const {e, t, img, icon} = kit;
  const action = (name, key, on) => { const label = t(key); return label && e(`div.act${on ? '.is-on' : ''}`, e('span.act-icon', icon(name)), e('span.act-label', label)); };
  const episode = (still, number, name, minutes, progress, eyebrow) => e('div.cw.ep',
    e('div.cw-art', img(`still-${still}`), e('span.cw-play.cw-play-solid', icon('play')), e('span.cw-time', t('%lldm', {args: [minutes]})), progress ? e(`span.cw-bar.p${progress}`) : null),
    e('span.ep-number', t('EPISODE %@', {args: [number]}), eyebrow && e('span.ep-next', eyebrow)),
    e('span.cw-title', name));
  return e('div.app.app-series',
    e('div.scroll',
      e('div.hero.hero-tall.hero-series', img('poster-severance'), statusBar(kit), e('span.close', icon('xmark')),
        e('div.hero-copy',
          e('div.chips', e('span.chip', '2022'), e('span.chip', t('%lld Seasons', {count: 2})), e('span.chip', 'Drama'), e('span.chip', 'Mystery')),
          e('div.chips', e('span.chip.chip-rating', 'TV-MA'), e('span.score', '8.4')))),
      e('div.page',
        e('div.play', icon('playfill'), t('Resume S%@·E%@', {args: ['2', '5']})),
        e('div.acts', action('heart', 'Favourite'), action('bookmarkfill', 'Watchlist', true), action('check', 'Watched'), action('shuffle', 'Shuffle'), action('arrowdown', 'Download')),
        e('p.overview', 'Mark leads a team of office workers whose memories have been surgically divided between their work and personal lives.'),
        e('p.credit', t('Starring %@', {args: ['Adam Scott, Britt Lower, Tramell Tillman']})),
        e('div.selectors',
          e('div.selector', icon('film'), e('span', '4K · HEVC')),
          e('div.selector', icon('speaker'), e('span', 'EAC3 5.1')),
          e('div.selector', icon('captions'), e('span', t('Auto: %@', {args: [{key: 'Off'}]})))),
        e('div.rail.rail-in.rail-seasons', e('span.pillchip', 'Season 1'), e('span.pillchip.is-on', 'Season 2'), e('span.pillchip', t('Specials'))),
        e('div.ep-head', e('h2.section', t('%@ Episodes', {args: ['Season 2']})), e('span', t('%lld episodes', {count: 10}))),
        e('div.rail.rail-in',
          episode('severance-5', '5', 'Trojan’s Horse', 50, 40),
          episode('severance-6', '6', 'Attila', 52, 0, t('Up Next')),
          episode('lastofus', '7', 'Chikhai Bardo', 53, 0)),
        e('h2.section', t('Cast & Crew')),
        e('div.rail.rail-in',
          e('div.person', e('span.person-face', 'AS'), e('span.person-name', 'Adam Scott'), e('span.person-role', 'Mark Scout')),
          e('div.person', e('span.person-face', 'BL'), e('span.person-name', 'Britt Lower'), e('span.person-role', 'Helly R.')),
          e('div.person', e('span.person-face', 'DE'), e('span.person-name', 'Dan Erickson'), e('span.person-role', t('Creator')))),
        e('h2.section', t('More Like This')),
        e('div.rail.rail-in.rail-last', poster(kit, 'penguin'), poster(kit, 'boys'), poster(kit, 'dune'), poster(kit, 'f1')))));
}

function library(kit) {
  const {e, t, img, icon} = kit;
  const card = (still, name) => e('div.lib-card', img(`still-${still}`), e('span', name));
  return e('div.app.app-library',
    statusBar(kit),
    e('div.scroll',
      e('div.lib-top', e('h1', t('Libraries')), e('span.lib-choose', icon('dice'), t('Choose for me'))),
      e('div.rail', card('oppenheimer', 'Movies'), card('lastofus', 'TV Shows'), card('penguin', 'Documentaries')),
      e('div.lib-bar',
        e('div.pill-seg', e('span.is-on', t('Watchlist')), e('span', t('Favourites')), e('span', t('Collections'))),
        e('span.round', icon('filter'))),
      e('div.grid',
        poster(kit, 'severance', 'Severance', t('%@ - Present', {args: ['2022']})), poster(kit, 'superman', 'Superman', '2025'), poster(kit, 'f1', 'F1', '2025'),
        poster(kit, 'jurassic', 'Jurassic World Rebirth', '2025'), poster(kit, 'verity', 'Verity', '2026'), poster(kit, 'penguin', 'The Penguin', '2024'),
        poster(kit, 'boys', 'The Boys', '2019 - 2026'), poster(kit, 'dune', 'Dune: Part Two', '2024'), poster(kit, 'dune', 'Dune', '2021'))),
    e('div.tabbar', e('span', icon('search')), e('i'), e('span.is-on', icon('stack'))));
}

function calendar(kit) {
  const {e, t, img, icon} = kit;
  const airing = (art, name, episode, time, premiere) => e('div.dl.cal-row',
    img(`poster-${art}`),
    e('div.dl-body', e('span.dl-title', name), e('span.dl-sub', episode), premiere && e('span.cal-chip', t('Premiere'))),
    e('span.cal-time', time));
  const day = (key, date) => { const label = t(key, {args: [date]}); return label && e('div.dl-head', label); };
  const week = [['do', 24], ['vr', 25], ['za', 26], ['zo', 27], ['ma', 28], ['di', 29], ['wo', 30]];
  return e('div.app.app-calendar',
    statusBar(kit),
    e('div.scroll',
      e('div.cal-bar', e('div.pill-seg.pill-seg-wide', e('span.is-on', t('Upcoming')), e('span', t('Trending'))), e('span.round', icon('grid'))),
      e('div.week', week.map(([name, number], index) => e(`div${index ? '' : '.is-today'}`, e('span', name), e('b', String(number))))),
      day('Today · %@', '24 dec'),
      airing('severance', 'Severance', e('span', t('S%@ E%@', {args: ['2', '5']}), ' · Trojan’s Horse'), '20:00'),
      airing('penguin', 'The Penguin', e('span', t('S%@ E%@', {args: ['1', '8']}), ' · A Great or Little Thing'), '21:30'),
      day('Tomorrow · %@', '25 dec'),
      airing('boys', 'The Boys', e('span', t('S%@ E%@', {args: ['5', '1']}), ' · Fifteen Inches of Sheer Dynamite'), '09:00', true),
      e('div.dl-head', 'za 27 dec'),
      airing('superman', 'Superman', t('Movie'), ''),
      airing('f1', 'F1', t('Movie'), ''),
      e('p.cal-all', t('Show all'))),
    e('div.tabbar', e('span', icon('search')), e('i'), e('span.is-on', icon('grid'))));
}

function search(kit) {
  const {e, t, img, icon} = kit;
  const chip = (key, on) => { const label = t(key); return label && e(`span.pillchip${on ? '.is-on' : ''}`, label); };
  const request = (art, name, year, badge) => e('div.dl',
    img(`poster-${art}`),
    e('div.dl-body', e('span.dl-title', name), e('span.dl-sub', year)),
    badge && e('span.req-badge', badge));
  return e('div.app.app-search',
    statusBar(kit),
    e('div.scroll',
      e('div.search-field', icon('search'), e('span.search-query', 'dune'), e('span.search-clear', icon('xmark'))),
      e('div.rail.rail-chips', chip('All', true), chip('Movies'), chip('Series'), e('span.pillchip', icon('tray'), t('My Requests'))),
      e('div.dl-head', t('Top Results'), e('span.dl-head-action.is-quiet', t('%lld results', {count: 2}))),
      e('div.rail', poster(kit, 'dune', 'Dune: Part Two', '2024'), poster(kit, 'dune', 'Dune', '2021')),
      e('h2.rail-title.rail-title-small', t('Available to request')),
      e('p.req-note', t('Not in the library yet · tap to request')),
      request('verity', 'Dune: Prophecy', '2024', t('Pending')),
      request('superman', 'Dune Messiah', '2026', t('On the way')),
      request('severance', 'Jodorowsky’s Dune', '2013', null),
      request('penguin', 'Children of Dune', '2003', t('In library')),
      e('h2.rail-title.rail-title-small', t('People')),
      e('div.rail.rail-last', e('div.person', e('span.person-face', 'DV'), e('span.person-name', 'Denis Villeneuve')), e('div.person', e('span.person-face', 'DL'), e('span.person-name', 'David Lynch')))),
    e('div.tabbar', e('span.is-on', icon('search')), e('i'), e('span', icon('house'))));
}

function profiles(kit) {
  const {e, t, img, icon} = kit;
  const wall = ['dune', 'penguin', 'jurassic', 'boys', 'verity', 'superman', 'f1', 'severance', 'boys', 'dune', 'superman', 'penguin', 'severance', 'f1', 'jurassic', 'verity', 'penguin', 'dune', 'boys', 'f1'];
  const who = (cls, face, name, server) => e(`div.who.${cls}`, e('span.who-face', face), name && e('span.who-name', name), server && e('span.who-server', server));
  return e('div.app.app-profiles',
    e('div.wall', wall.map(name => img(`poster-${name}`))),
    statusBar(kit),
    e('h1.who-title', t('Who’s watching?')),
    e('div.orbit',
      who('who-far', icon('plus'), t('Add Profile')),
      who('who-main', 'B', 'blur', 'Silo'),
      who('who-far', 'T', 'tester', e('span', t('Signed out')))),
    e('p.who-foot', '© 2026 Vivid™'));
}

function signIn(kit) {
  const {e, t, icon} = kit;
  return e('div.app.app-signin',
    statusBar(kit),
    e('div.signin',
      e('h1.signin-title', t('Sign in')),
      e('p.signin-server', 'silo.example.com'),
      e('p.signin-label', t('Account')),
      e('div.signin-field', t('Username')),
      e('div.signin-field', t('Password')),
      e('div.signin-button', t('Sign in')),
      e('div.signin-other', e('span.act-icon', icon('swap')), e('span.act-label', t('Other server')))));
}

function subtitles(kit) {
  const {e, t, img, icon} = kit;
  const mine = () => t('Applies to %@ on this %@.', {args: ['blur', 'iPhone']});
  return e('div.app.app-settings',
    e('div.scroll',
      e('div.set-stage.set-stage-subtitles', img('frame-dune'), statusBar(kit), e('span.close', icon('back')),
        e('p.set-stage-caption', t('A little dialogue, a lot of story.'))),
      e('h1.set-title', t('Subtitles')),
      panel(kit, null, [explained(kit, 'Use Device Settings', 'Follow the subtitle language and style set in Accessibility on this device.', false)]),
      panel(kit, 'Language', [
        value(kit, 'Language', t('No preference')),
        (line => line && (line.classList.add('is-dim'), line))(value(kit, 'Backup Language', t('None'))),
        menu(kit, 'Show Subtitles', t('Auto')),
        big(kit, 'Show Forced Subtitles'),
        big(kit, 'Prefer SDH', false),
      ], foot(kit, mine())),
      panel(kit, null, [explained(kit, 'Show Subtitles on Skip Back', 'When subtitles are off, skipping back up to a minute shows them until playback returns to where you were.')]),
      panel(kit, 'Appearance', [value(kit, 'Appearance', t('Default'))], foot(kit, mine()))));
}

// ---------------------------------------------------------------- Apple TV

const tvBar = ({e, icon}, on) => e('div.tv-bar', e(`span${on === 'search' ? '.is-on' : ''}`, icon('search')), e('i'), e(`span${on === 'home' ? '.is-on' : ''}`, icon('house')), e(`span${on === 'library' ? '.is-on' : ''}`, icon('stack')), e(`span${on === 'calendar' ? '.is-on' : ''}`, icon('grid')), e('i'), e('span.tv-bar-face', 'B'));
const tvPoster = ({e, img}, name, label, sub, focus) => e(`div.tvp${focus ? '.is-focus' : ''}`, img(`poster-${name}`), label && e('span.tvp-title', label), sub && e('span.tvp-sub', sub));

function tvHome(kit) {
  const {e, t, img} = kit;
  const card = (still, minutes, progress, name, sub, focus) => e(`div.tvc${focus ? '.is-focus' : ''}`,
    e('div.cw-art', img(`still-${still}`), e('span.cw-time', t('%lldm', {args: [minutes]})), e(`span.cw-bar.p${progress}`)),
    e('span.tvp-title', name), e('span.tvp-sub', sub));
  return e('div.app.app-tv.app-tvhome',
    tvBar(kit, 'home'),
    e('div.tv-page',
      e('h2.tv-row-title', t('Continue Watching')),
      e('div.tv-row',
        card('sinners', 75, 45, 'Sinners', '2025'),
        card('penguin', 31, 40, 'The Penguin', e('span', t('S%@ E%@', {args: ['1', '6']}), ' · Gold Summit')),
        card('oppenheimer', 69, 45, 'Oppenheimer', '2023', true),
        card('lastofus', 42, 25, 'The Last of Us', e('span', t('S%@ E%@', {args: ['2', '3']}), ' · The Path')),
        card('severance-5', 50, 30, 'Severance', e('span', t('S%@ E%@', {args: ['2', '5']})))),
      e('h2.tv-row-title', 'Featured'),
      e('div.tv-row', tvPoster(kit, 'dune', 'Dune: Part Two', '2024'), tvPoster(kit, 'penguin', 'The Penguin', '2024'), tvPoster(kit, 'jurassic', 'Jurassic World Reb...', '2025'), tvPoster(kit, 'boys', 'The Boys', t('%@ - Present', {args: ['2019']})), tvPoster(kit, 'verity', 'Verity', '2026'), tvPoster(kit, 'superman', 'Superman', '2025'), tvPoster(kit, 'f1', 'F1', '2025'), tvPoster(kit, 'severance', 'Severance', '2022'))));
}

function tvSeries(kit) {
  const {e, t, img, icon} = kit;
  const episode = (still, number, name, about, minutes, date, focus) => e(`div.tvc.tve${focus ? '.is-focus' : ''}`,
    e('div.cw-art', img(`still-${still}`), e('span.cw-time', t('%lldm', {args: [minutes]}))),
    e('span.tvp-title', e('em', `${number} · `), name), e('span.tve-about', about), e('span.tvp-sub', date));
  return e('div.app.app-tv.app-tvseries',
    img('still-severance-6', 'tv-glow'),
    e('div.tv-page',
      e('div.tvs-top',
        e('div',
          e('h1.tv-wordmark', 'Severance'),
          e('p.tv-season', 'Season 2', icon('back'), icon('chevron')),
          e('p.tv-meta', t('%lld Episodes', {count: 10}), ' · 2025'),
          e('p.tv-overview', 'Mark and his friends learn the dire consequences of trifling with the severance barrier, leading them further down a path of woe.'),
          e('div.tv-actions',
            e('span.tv-play', icon('playfill'), t('Resume S%@:E%@', {args: ['2', '5']})),
            e('span.tv-pill', icon('shuffle'), t('Shuffle')),
            e('span.tv-pill', icon('check'), t('Mark Season Watched')),
            e('span.tv-pill', t('Go to Series')))),
        img('poster-severance', 'tv-poster')),
      e('div.tv-row',
        episode('lastofus', '4', 'Woe’s Hollow', 'The team participates in a group activity.', 24, '6 feb 2025'),
        episode('severance-5', '5', 'Trojan’s Horse', 'Tensions emerge after the team suffers a loss.', 50, '13 feb 2025', true),
        episode('severance-6', '6', 'Attila', 'Bonds are tested. Mark continues on his path of discovery.', 52, '20 feb 2025'),
        episode('oppenheimer', '7', 'Chikhai Bardo', 'An old romance intersects with a deadly present threat.', 53, '27 feb 2025'))));
}

function tvPlayer(kit) {
  const {e, t, img, icon} = kit;
  const tab = (key, on) => { const label = t(key); return label && e(`span${on ? '.is-on' : ''}`, label); };
  const track = (name, on) => name && e(`div.tvh-row${on ? '.is-on' : ''}`, e('span', name), on && icon('tick'));
  const option = (key, shown) => { const label = t(key); return label && e('div.tvh-row', e('span', label), e('b', shown)); };
  return e('div.app.app-tv.app-tvplayer',
    img('frame-dune', 'tv-backdrop'),
    e('div.tvh',
      e('div.tvh-tabs', tab('Info'), tab('Audio'), tab('Subtitles', true), tab('Chapters'), tab('Queue'), tab('Stats')),
      e('div.tvh-panes',
        e('div', track(t('Off')), track('English'), track(t('%@ (SDH)', {args: ['English']})), track('Nederlands', true), track(t('%@ (Forced)', {args: ['Nederlands']})),
          e('p.tvh-head', t('SECONDARY')), track(t('Off'), true)),
        e('div', option('Subtitle Delay', t('%lld ms', {args: [0]})), option('Subtitle Size', t('Medium')), option('Subtitle Position', t('Bottom')),
          e('div.tvh-card', e('p.tvh-head', t('SUBTITLE APPEARANCE')), e('span', t('Style and colors')), icon('chevron'))))),
    e('span.tv-skip', t('Skip Intro')),
    e('div.tv-scrub', e('p', 'Dune: Part Two'), e('span.timeline-bar'), e('div.timeline-times', e('span', '1:02:03'), e('span', t('%@ left', {args: ['1:44:57']})))));
}

function tvLibrary(kit) {
  const {e, t, icon} = kit;
  return e('div.app.app-tv.app-tvhome',
    tvBar(kit, 'library'),
    e('div.tv-page',
      e('h1.tv-title', 'Movies'),
      e('div.tv-tools',
        e('span.tv-pill.is-outline', icon('sort'), t('Sort · %@ %@', {args: [{key: 'Title'}, {key: 'A–Z'}]})),
        e('span.tv-pill.is-outline', icon('filter'), t('Filter')),
        e('span.tv-pill.is-outline', icon('dice'), t('Choose for me')),
        e('span.tv-pill.is-outline.tv-right', t('A–Z'))),
      e('div.tv-grid',
        tvPoster(kit, 'boys', 'The Boys', '2019', true), tvPoster(kit, 'dune', 'Dune: Part Two', '2024'), tvPoster(kit, 'f1', 'F1', '2025'), tvPoster(kit, 'jurassic', 'Jurassic World Re...', '2025'), tvPoster(kit, 'penguin', 'The Penguin', '2024'), tvPoster(kit, 'severance', 'Severance', '2022'), tvPoster(kit, 'superman', 'Superman', '2025'),
        tvPoster(kit, 'verity', 'Verity'), tvPoster(kit, 'dune', 'Dune'), tvPoster(kit, 'superman', 'Man of Steel'), tvPoster(kit, 'f1', 'Rush'), tvPoster(kit, 'penguin', 'The Batman'), tvPoster(kit, 'jurassic', 'Jurassic Park'), tvPoster(kit, 'boys', 'Gen V'))));
}

function tvCalendar(kit) {
  const {e, t, img, icon} = kit;
  const airing = (still, name, episode, time, premiere, focus) => e(`div.tvc${focus ? '.is-focus' : ''}`,
    e('div.cw-art', img(`still-${still}`), premiere && e('span.cal-chip', t('Premiere')), time && e('span.cw-time', time)),
    e('span.tvp-title', name), e('span.tvp-sub', episode));
  return e('div.app.app-tv.app-tvhome',
    tvBar(kit, 'calendar'),
    e('div.tv-page',
      e('div.tv-tools', e('div.tv-seg', e('span.is-on', t('Upcoming')), e('span', t('Trending'))), e('span.tv-pill.is-outline.tv-right', icon('filter'), t('Filter'))),
      e('h2.tv-row-title.is-day', t('Today · %@', {args: ['24 dec']})),
      e('div.tv-row',
        airing('severance-5', 'Severance', e('span', t('S%@ E%@', {args: ['2', '5']}), ' · Trojan’s Horse'), '20:00', false, true),
        airing('penguin', 'The Penguin', e('span', t('S%@ E%@', {args: ['1', '8']}), ' · A Great or Little Thing'), '21:30'),
        airing('lastofus', 'The Last of Us', e('span', t('S%@ E%@', {args: ['2', '4']}), ' · Day One'), '22:00', true)),
      e('h2.tv-row-title.is-day', t('Tomorrow · %@', {args: ['25 dec']})),
      e('div.tv-row',
        airing('oppenheimer', 'Oppenheimer', t('Movie')),
        airing('sinners', 'Sinners', t('Movie')),
        airing('severance-6', 'Severance', t('series.typeLabel'))),
      e('p.tv-credit', t('Air times from TVmaze, shown in your time zone.'))));
}

function tvSearch(kit) {
  const {e, t, icon} = kit;
  const chip = (key, on) => { const label = t(key); return label && e(`span${on ? '.is-on' : ''}`, label); };
  const wanted = (name, label, badge) => e('div.tvp', kit.img(`poster-${name}`), badge && e('span.req-badge', badge), e('span.tvp-title', label));
  return e('div.app.app-tv.app-tvhome',
    tvBar(kit, 'search'),
    e('div.tv-page',
      e('div.tv-search', icon('search'), e('span', 'dune'), e('small', t('Search movies and series...'))),
      e('div.tv-tools', e('div.tv-seg', chip('All', true), chip('Movies'), chip('Series')), e('span.tv-pill.is-outline', icon('tray'), t('My Requests')), e('span.tv-count.tv-right', t('%lld results', {count: 2}))),
      e('div.tv-cols',
        e('div', e('h2.tv-row-title', t('Top Results')), e('div.tv-row', tvPoster(kit, 'dune', 'Dune: Part Two', '2024', true), tvPoster(kit, 'dune', 'Dune', '2021'))),
        e('div', e('h2.tv-row-title', t('Available to request'), e('small', t('Not in the library yet · tap to request'))),
          e('div.tv-row', wanted('verity', 'Dune: Prophecy', t('Pending')), wanted('superman', 'Dune Messiah', t('On the way')), wanted('severance', 'Jodorowsky’s Dune'), wanted('penguin', 'Children of Dune', t('In library')))))));
}

// One Settings page: the list of pages on the left, the chosen one on the right.
const tvSettingsPage = (active, lead, body) => kit => {
  const {e, t, icon} = kit;
  const pages = [['General', 'App and navigation'], ['Home', 'Spotlight, Home sections, studios and collections.'], ['Playback', 'Quality, audio and episodes'], ['Subtitles', 'Language and appearance'], ['Servers', 'Connection and version'], ['Requests', 'Media requests'], ['Plugins', 'Trailers and watched history'], ['Diagnostics', 'Crash and hang reports'], ['About', 'App details and contact']];
  const kitPlus = {
    ...kit,
    head: key => e('h3', t(key)),
    choice: (name, detail, shown) => { const label = t(name); return label && e('div.tvs-row', e('div', e('strong', label), detail && e('span', t(detail))), shown !== undefined && e('span.tvs-value', shown, icon('chevron'))); },
    flip: (name, detail, on = true) => { const label = t(name); return label && e('div.tvs-row', e('div', e('strong', label), detail && e('span', t(detail))), e('span.tvs-value', t(on ? 'On' : 'Off'))); },
    note: (...keys) => e('p.tvs-foot', keys.flatMap((key, index) => [index ? ' ' : null, typeof key === 'string' ? t(key) : key])),
    mine: () => t('Applies to %@ on this Apple TV.', {args: ['blur']}),
    all: () => t('Applies to every profile on this Apple TV.'),
  };
  return e('div.app.app-tv.app-tvs',
    e('div.tvs-side', e('h1', t('Settings')), pages.map(([name, caption]) => { const label = t(name); return label && e(`div.tvs-page${name === active ? '.is-on' : ''}`, e('strong', label), e('span', t(caption))); })),
    e('div.tvs-pane', e('h2', t(active)), e('p.tvs-lead', t(lead)), body(kitPlus)));
};
const tvGeneral = tvSettingsPage('General', 'App-level options for this Apple TV.', k => [
  k.head('LANGUAGE'), k.choice('Language', 'The language Vivid uses for its own text.', 'Nederlands'), k.note('Takes effect after you reopen Vivid.', k.all()),
  k.head('APPEARANCE'), k.choice('Theme Mode', null, null),
  k.head('POSTERS'), k.choice('Poster Titles', 'The text under posters in Home, Library and Search.', k.t('Title & Year')), k.choice('Use Profile Default', 'Go back to Title & Year.'),
  k.head('TAB BAR'), k.choice('Customise Tab Bar', null, null),
]);
const tvHomeSettings = tvSettingsPage('Home', 'Spotlight, Home sections, studios and collections.', k => [
  k.choice('Spotlight', 'Choose up to three Home rows for the Spotlight at the top of Home.', null),
  k.choice('Home Sections', 'Show, hide and order the rows on Home.', null),
  k.choice('Studios & Networks', 'A row of studio and network logos, pinned under the Spotlight.', k.t('On')),
  k.choice('Collections', 'One row of your server’s collections, the last row on Home.', k.t('Off')),
  k.flip('Combine Next Up with Continue Watching', 'Show one row instead of two.'),
  k.note(k.mine()),
  k.head('STORAGE'), k.choice('Home Cache', 'Home rows saved on this device so Home opens quickly.', null),
]);
const tvPlayback = tvSettingsPage('Playback', 'Streaming quality, audio and episode behavior for this Apple TV.', k => [
  k.head('STREAMING'), k.choice('Quality', 'Preferred playback resolution and bitrate.', k.t('Auto')),
  k.flip('Cinema Intros', 'Play your server’s trailers and pre-rolls before a movie you start from the beginning.', false),
  k.note('Vivid manages buffering automatically.', k.mine()),
  k.head('CONNECTION'), k.flip('Direct Connections', 'Play over a direct connection when your Silo server allows it. Turn off to always use the normal connection.'), k.note(k.all()),
  k.head('AUDIO'), k.choice('Audio Language', 'The language Vivid picks first when a title has several audio tracks.', k.t('No preference')),
  k.flip('Volume Boost', 'Play louder than Vivid’s standard volume.', false), k.choice('Boost Level', 'How much louder Volume Boost makes audio.', k.t('%lld%%', {args: [150]})),
  k.flip('Enhanced Dialogue', 'Lower music and effects so voices are easier to hear.', false),
  k.head('THEME MUSIC'), k.flip('Play Theme Music', 'Play a title’s theme song quietly while its page is open.'), k.choice('Volume', 'How loud theme music plays.', k.t('%lld%%', {args: [30]})),
  k.head('EPISODES'), k.flip('Auto-Play Next Episode', 'Start the next episode when one finishes.'), k.choice('Still Watching', 'Next Up waits for you after this many episodes play in a row without a press or touch.', k.t('Off')), k.choice('Show Next Up', 'When the next episode card appears.', k.t('30 seconds before end')),
  k.flip('Auto-Skip Intros', 'Automatically skip intros when timestamps are available.'), k.flip('Auto-Skip Recaps', 'Automatically skip recaps when timestamps are available.'), k.flip('Auto-Skip Credits', 'Automatically skip credits when timestamps are available.', false),
  k.flip('Hide Episode Spoilers', 'Blur the preview and scramble the description of episodes you haven’t reached yet.', false), k.note(k.mine()),
]);
const tvSubtitles = tvSettingsPage('Subtitles', 'Language, behavior, and on-screen appearance.', k => [
  k.flip('Use Device Settings', 'Follow the subtitle language and style set in Accessibility on this device.', false),
  k.head('LANGUAGE'), k.choice('Language', 'The language Vivid picks first for subtitles.', k.t('No preference')),
  k.choice('Backup Language', 'Used when a title has no subtitles in your first language.', k.t('None')),
  k.choice('Show Subtitles', 'Auto shows subtitles when the audio isn’t in your language.', k.t('Auto')),
  k.flip('Show Forced Subtitles', 'Subtitles for foreign-language lines and signs.'), k.flip('Prefer SDH', 'Choose subtitles that also describe sounds when a title has them.', false), k.note(k.mine()),
  k.flip('Show Subtitles on Skip Back', 'When subtitles are off, skipping back up to a minute shows them until playback returns to where you were.'),
  k.head('APPEARANCE'), k.choice('Appearance', 'Font, size, colour, outline, background and position.', k.t('Default')), k.note(k.mine()),
]);

function tvProfiles(kit) {
  const {e, t, img, icon} = kit;
  const wall = ['dune', 'penguin', 'jurassic', 'boys', 'verity', 'superman', 'f1', 'severance', 'boys', 'dune', 'superman', 'penguin', 'severance', 'f1', 'jurassic', 'verity', 'penguin', 'dune', 'boys', 'f1', 'verity', 'superman', 'jurassic', 'severance', 'dune', 'boys', 'f1', 'penguin'];
  const who = (cls, face, name, server) => e(`div.who.${cls}`, e('span.who-face', face), name && e('span.who-name', name), server && e('span.who-server', server));
  return e('div.app.app-tv.app-profiles.app-tvprofiles',
    e('div.wall', wall.map(name => img(`poster-${name}`))),
    e('h1.who-title', t('Who’s watching?')),
    e('div.orbit', who('who-far', icon('plus'), t('Add Profile')), who('who-main', 'B', 'blur', 'Silo'), who('who-far', 'T', 'tester', e('span', 'Emby · ', t('Signed out')))),
    e('p.who-hint', t('Move left or right to choose a profile.')),
    e('p.who-foot', '© 2026 Vivid™'));
}

function tvSignIn(kit) {
  const {e, t} = kit;
  const field = (name, detail, shown) => { const label = t(name); return label && e('div.tvs-row', e('div', e('strong', label), detail && e('span', t(detail))), e('span.tvs-value', shown)); };
  return e('div.app.app-tv.app-tvs.app-tvsignin',
    e('div.tvs-side', e('h1', t('Sign in')), e('p.tvs-lead', 'silo.example.com'), e('p.tvs-foot', t('Signing in saves this profile and its server together. Saved servers are available in Manage Servers and when adding another profile.'))),
    e('div.tvs-pane',
      e('h3', t('ACCOUNT')),
      field('Username', 'Your username on this server.', 'blur'),
      field('Password', null, '••••••••'),
      e('div.tvs-row.is-focus', e('div', e('strong', t('Sign in')))),
      e('div.tvs-row', e('div', e('strong', t('Sign in with a password')))),
      e('h3', t('SERVER')),
      e('div.tvs-row', e('div', e('strong', t('Use another server')), e('span', t('Sign in to another server.'))))));
}

// One list of pages. A page a device doesn't have leaves that side out, and
// `near` is where to go when switching to the device that lacks it.
export const pages = [
  {id: 'home', name: 'Home', phone: home, tv: tvHome},
  {id: 'title', name: 'A film', phone: title, tv: television},
  {id: 'series', name: 'A series', phone: series, tv: tvSeries},
  {id: 'player', name: 'Player', phone: player, tv: tvPlayer},
  {id: 'library', name: 'Library', phone: library, tv: tvLibrary},
  {id: 'search', name: 'Search', phone: search, tv: tvSearch},
  {id: 'calendar', name: 'Calendar', phone: calendar, tv: tvCalendar},
  {id: 'downloads', name: 'Downloads', phone: downloads, near: 'library'},
  {id: 'general', name: 'General settings', tv: tvGeneral, near: 'settings'},
  {id: 'home-settings', name: 'Home settings', tv: tvHomeSettings, near: 'settings'},
  {id: 'settings', name: 'Playback settings', phone: settings, tv: tvPlayback},
  {id: 'subtitles', name: 'Subtitle settings', phone: subtitles, tv: tvSubtitles},
  {id: 'profiles', name: 'Who’s watching', phone: profiles, tv: tvProfiles},
  {id: 'signin', name: 'Sign in', phone: signIn, tv: tvSignIn},
];

// Line icons on a 24 by 24 grid. `fill` ones are solid.
export const icons = {
  play: {fill: 'M8 5.5v13l11-6.5z'},
  playfill: {fill: 'M7 4.5v15l13-7.5z'},
  pause: {fill: 'M7 5h3.6v14H7zM13.4 5H17v14h-3.6z'},
  pausesmall: {fill: 'M8.5 7h2.4v10H8.5zM13.1 7h2.4v10h-2.4z'},
  heart: {d: 'M12 20s-7-4.4-7-9.6A3.9 3.9 0 0 1 12 8a3.9 3.9 0 0 1 7 2.4C19 15.600 12 20 12 20z'},
  bookmark: {d: 'M7 4.500h10v15l-5-4-5 4z'},
  check: {d: 'M12 3.500a8.500 8.500 0 1 0 0 17 8.500 8.500 0 0 0 0-17zM8.300 12.300l2.500 2.500 4.900-5.300'},
  download: {d: 'M12 3.500a8.500 8.500 0 1 0 0 17 8.500 8.500 0 0 0 0-17zM12 7.500v8M8.700 12.400l3.300 3.300 3.300-3.300'},
  more: {fill: 'M5.500 10.400a1.600 1.600 0 1 0 0 3.200 1.600 1.600 0 0 0 0-3.200zM12 10.400a1.600 1.600 0 1 0 0 3.200 1.600 1.600 0 0 0 0-3.200zM18.500 10.400a1.600 1.600 0 1 0 0 3.200 1.600 1.600 0 0 0 0-3.200z'},
  xmark: {d: 'M6.500 6.500l11 11M17.500 6.500l-11 11'},
  back: {d: 'M14.500 5l-7 7 7 7'},
  chevron: {d: 'M9.500 6l6 6-6 6'},
  tick: {d: 'M5 12.500l4.500 4.500L19 7'},
  minus: {d: 'M6 12h12'},
  plus: {d: 'M6 12h12M12 6v12'},
  search: {d: 'M10.500 4a6.500 6.500 0 1 0 0 13 6.500 6.500 0 0 0 0-13zM15.300 15.300L20 20'},
  house: {d: 'M4 11.200L12 4.500l8 6.700M6.200 9.800V19.500h11.600V9.800M10 19.500v-5h4v5'},
  film: {d: 'M7 8.500h10v11H7zM8.500 6h7M10 3.700h4'},
  speaker: {d: 'M4 9.500h3.500L12 6v12l-4.500-3.500H4zM15.500 9.300a4 4 0 0 1 0 5.400M18 7a7.500 7.500 0 0 1 0 10'},
  captions: {d: 'M4.500 5h15a1.500 1.500 0 0 1 1.500 1.500v8.500a1.500 1.500 0 0 1-1.500 1.500H11l-4 3.500V16.500H4.500A1.500 1.500 0 0 1 3 15V6.500A1.500 1.500 0 0 1 4.500 5zM7 9.500h6M15.500 9.500H17M7 12.800h2M11.500 12.800H17'},
  airplay: {d: 'M7 16.500H4.500V5.500h15v11H17M12 14l5 6H7z'},
  gauge: {d: 'M4.500 16a7.500 7.500 0 1 1 15 0M12 16l3.500-5'},
  list: {d: 'M9 7h11M9 12h11M9 17h11M4.500 7h.01M4.500 12h.01M4.500 17h.01'},
  back10: {d: 'M5.500 12a6.500 6.500 0 1 0 2-4.700M7.500 3.500v4h4'},
  forward10: {d: 'M18.500 12a6.500 6.500 0 1 1-2-4.700M16.500 3.500v4h-4'},
  sort: {d: 'M7 5v14M7 19l-3-3M7 19l3-3M17 19V5M17 5l-3 3M17 5l3 3'},
  filter: {d: 'M4 7h16M7 12h10M10 17h4'},
  dice: {d: 'M5.500 4h13a1.500 1.500 0 0 1 1.500 1.500v13a1.500 1.500 0 0 1-1.500 1.500h-13A1.500 1.500 0 0 1 4 18.500v-13A1.500 1.500 0 0 1 5.500 4zM8.500 8.500h.01M15.500 8.500h.01M12 12h.01M8.500 15.500h.01M15.500 15.500h.01'},
  tray: {d: 'M4 13l2.500-7.500h11L20 13v5.500H4zM4 13h4.500l1 2.500h5l1-2.500H20'},
  swap: {d: 'M5 9h14M19 9l-3.500-3.500M19 15H5M5 15l3.500 3.500'},
  shuffle: {d: 'M4 7h3.500l8 10H20M20 17l-2.500-2.500M20 17l-2.500 2.500M4 17h3.500l2-2.500M13.500 9.500l2-2.500H20M20 7l-2.500-2.500M20 7l-2.500 2.500'},
  updown: {d: 'M8 9.500l4-4 4 4M8 14.500l4 4 4-4'},
  bookmarkfill: {fill: 'M7 4h10a.500.500 0 0 1 .500.500v15.500l-5.500-4.400L6.500 20V4.500A.500.500 0 0 1 7 4z'},
  arrowdown: {d: 'M12 5v11M7.500 12l4.500 4.500 4.500-4.500M6.500 19.500h11'},
  stack: {d: 'M6 9.500h12v10H6zM7.500 6.800h9M9 4.200h6'},
  grid: {d: 'M4.500 6h15v13h-15zM4.500 10.500h15M9.500 10.500V19M14.500 10.500V19M8 4v3M16 4v3'},
  signal: {fill: 'M3 15h3v4H3zM8 12h3v7H8zM13 9h3v10h-3zM18 5.500h3V19h-3z'},
  wifi: {d: 'M3.500 9.500a12.500 12.500 0 0 1 17 0M6.500 12.800a8 8 0 0 1 11 0M9.500 16a3.800 3.800 0 0 1 5 0'},
  battery: {fill: 'M2 8.500A2.500 2.500 0 0 1 4.500 6h13A2.500 2.500 0 0 1 20 8.500v7a2.500 2.500 0 0 1-2.500 2.500h-13A2.500 2.500 0 0 1 2 15.500zM21.300 10h.7a1 1 0 0 1 1 1v2a1 1 0 0 1-1 1h-.7z'},
};
