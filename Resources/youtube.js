(() => {
  const request = /*REQUEST*/;
  const video = document.querySelector('video.html5-main-video') || document.querySelector('video');
  if (!video) return JSON.stringify({error: 'На этой вкладке нет видеоплеера. Откройте ролик на YouTube.'});
  const state = () => ({
    service: 'youtube', title: document.title.replace(/ - YouTube$/, ''),
    playing: !video.paused && !video.ended,
    position: Number.isFinite(video.currentTime) ? video.currentTime : 0,
    duration: Number.isFinite(video.duration) ? video.duration : 0
  });
  if (request.action === 'toggle') {
    if (video.paused || video.ended) video.play().catch(() => {}); else video.pause();
  } else if (request.action === 'play') {
    video.play().catch(() => {});
  } else if (request.action === 'pause') {
    video.pause();
  } else if (request.action === 'seekBack' || request.action === 'seekForward') {
    let lower = 0, upper = Number.isFinite(video.duration) ? video.duration : Infinity;
    if (!Number.isFinite(video.duration)) {
      if (!video.seekable.length) return JSON.stringify({error: 'Этот прямой эфир не поддерживает перемотку.'});
      // Stay in the seekable range containing the current playback point, when possible.
      let range = video.seekable.length - 1;
      for (let i = 0; i < video.seekable.length; i++) {
        if (video.currentTime >= video.seekable.start(i) && video.currentTime <= video.seekable.end(i)) range = i;
      }
      lower = video.seekable.start(range); upper = video.seekable.end(range);
    }
    const delta = request.action === 'seekBack' ? -15 : 15;
    video.currentTime = Math.max(lower, Math.min(upper, video.currentTime + delta));
  }
  return JSON.stringify(state());
})()

