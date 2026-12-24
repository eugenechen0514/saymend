// 示範影片：字幕顯示在影片上方（不蓋住小窗），進畫面才播，按鈕切換有聲重播。
const reduceMotion = matchMedia('(prefers-reduced-motion: reduce)').matches

for (const figure of document.querySelectorAll('.demo')) {
  const video = figure.querySelector('video')
  const line = figure.querySelector('.say')
  const button = figure.querySelector('.sound')
  const track = video.textTracks[0]

  if (track && line) {
    track.mode = 'hidden'
    track.addEventListener('cuechange', () => {
      const cue = track.activeCues?.[0]
      if (!cue) return
      const [who, ...rest] = cue.text.split('｜')
      line.replaceChildren()
      if (rest.length === 0) {
        line.textContent = who
        return
      }
      const label = document.createElement('b')
      label.textContent = who
      const words = document.createElement('span')
      words.textContent = rest.join('｜')
      line.append(label, words)
    })
  }

  // 使用者自己按過播放／暫停後，就不再替他自動播
  let isAuto = !reduceMotion
  if (reduceMotion) video.controls = true

  new IntersectionObserver(([entry]) => {
    if (!isAuto) return
    if (entry.isIntersecting) video.play().catch(() => {})
    else video.pause()
  }, { threshold: 0.25 }).observe(video)

  button?.addEventListener('click', () => {
    isAuto = false
    if (video.muted) {
      for (const other of document.querySelectorAll('.demo video')) if (other !== video) other.muted = true
      video.muted = false
      video.controls = true
      video.currentTime = 0
      video.play().catch(() => {})
    } else {
      video.muted = true
    }
  })
  video.addEventListener('volumechange', () => {
    if (button) button.textContent = video.muted ? button.dataset.on : button.dataset.off
  })
}

for (const button of document.querySelectorAll('.copy')) {
  const label = button.textContent
  button.addEventListener('click', async () => {
    try {
      await navigator.clipboard.writeText(button.previousElementSibling.textContent)
      button.textContent = button.dataset.done
    } catch {
      getSelection().selectAllChildren(button.previousElementSibling)
    }
    setTimeout(() => { button.textContent = label }, 1600)
  })
}
