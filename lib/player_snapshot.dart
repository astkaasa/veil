// Only accept a URL bound to this player. Resource timing is page-wide
// and may contain masters for recommendations or advertisements.
const playerSnapshot = r'''(()=>{
    if(document.querySelector('#challenge-form,#cf-challenge-running,#challenge-stage,form[action*="/cdn-cgi/challenge-platform/"]') ||
       /^(just a moment|attention required!.*cloudflare|verify you are human)/i.test(document.title.trim()))
      return JSON.stringify({page:location.href,error:'verify'});
    const eligible=v=>!v.closest('.thumbnail,.video-card,.ads,.preview,[data-preview],.related');
    const players=[...document.querySelectorAll('video.player,video#video,video#player,#player video')].filter(eligible);
    const videos=players.length ? players : [...document.querySelectorAll('main video')].filter(eligible);
    if(videos.length!==1) return null;
    const v=videos[0];
    if(!v.__veilCentered && window.__veilCenterPlayer){
      v.__veilCentered=true;
      v.scrollIntoView({block:'center'});
    }
    const player=v.plyr || v.player;
    const hls=[v.hls,v._hls,window.hls,player && player.hls,player && player.media===v && player._hls].find(h=>h && h.media===v);
    const sources=[v.currentSrc,v.src,hls && hls.url,
      ...[...v.querySelectorAll('source')].map(s=>s.src)];
    // A player may expose only its selected rendition while using MediaSource.
    if(hls && hls.levels && hls.currentLevel>=0){
      const level=hls.levels[hls.currentLevel];
      if(level && level.url) sources.push(...[].concat(level.url));
    }
    const stream=sources.find(s=>typeof s==='string' && /\.m3u8(?:[?#]|$)/i.test(s) &&
      !/preview|trailer|\/ads\//i.test(s));
    return stream ? JSON.stringify({page:location.href,agent:navigator.userAgent,stream}) : null;
  })()''';
