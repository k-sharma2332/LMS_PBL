export type BeforeInstallPromptEvent = Event & {
  prompt: () => Promise<void>
  userChoice: Promise<{ outcome: 'accepted' | 'dismissed'; platform: string }>
}

declare global {
  interface Window {
    skillQuestInstallPrompt: BeforeInstallPromptEvent | null
  }
}

export function capturePwaInstallEvents() {
  if (typeof window === 'undefined') return

  window.addEventListener('beforeinstallprompt', (event: Event) => {
    event.preventDefault()
    window.skillQuestInstallPrompt = event as BeforeInstallPromptEvent
  })

  window.addEventListener('appinstalled', () => {
    window.skillQuestInstallPrompt = null
  })
}

export function isAppleMobileDevice() {
  if (typeof navigator === 'undefined') return false

  const isIOS = /iPad|iPhone|iPod/.test(navigator.userAgent)
  const isIPadDesktopMode = navigator.platform === 'MacIntel' && navigator.maxTouchPoints > 1
  return isIOS || isIPadDesktopMode
}
