import { defineConfig } from 'vitepress'

const repo = 'https://github.com/hubo1989/TransFrame2'
const releases = `${repo}/releases/latest`

// GitHub Pages project site; `head` links are not rewritten automatically, so they use this prefix.
const base = '/TransFrame2/'

const enSidebar = [
  {
    text: 'Getting Started',
    collapsed: false,
    items: [
      { text: 'Install & First Launch', link: '/guide/getting-started' },
      { text: 'Capture & Annotate', link: '/guide/capture-annotate' },
      { text: 'OCR & Markdown Export', link: '/guide/ocr-markdown' },
      { text: 'Translation & Polish', link: '/guide/translate-polish' },
      { text: 'Keyboard Shortcuts', link: '/guide/shortcuts' },
      { text: 'Privacy & Security', link: '/guide/privacy' },
      { text: 'FAQ', link: '/guide/faq' }
    ]
  },
  {
    text: 'Project',
    collapsed: false,
    items: [{ text: 'Changelog', link: '/changelog' }]
  }
]

const zhSidebar = [
  {
    text: '开始使用',
    collapsed: false,
    items: [
      { text: '安装与首次启动', link: '/zh-CN/guide/getting-started' },
      { text: '截图与标注', link: '/zh-CN/guide/capture-annotate' },
      { text: 'OCR 与 Markdown 导出', link: '/zh-CN/guide/ocr-markdown' },
      { text: '翻译与文本润色', link: '/zh-CN/guide/translate-polish' },
      { text: '快捷键速查', link: '/zh-CN/guide/shortcuts' },
      { text: '隐私与安全', link: '/zh-CN/guide/privacy' },
      { text: '常见问题', link: '/zh-CN/guide/faq' }
    ]
  },
  {
    text: '项目',
    collapsed: false,
    items: [{ text: '更新日志', link: '/zh-CN/changelog' }]
  }
]

export default defineConfig({
  base,
  cleanUrls: true,
  ignoreDeadLinks: false,
  lastUpdated: false,
  // docs-site/README.md is contributor documentation, not a page.
  srcExclude: ['README.md'],
  head: [['link', { rel: 'icon', href: `${base}favicon.svg`, type: 'image/svg+xml' }]],
  locales: {
    root: {
      label: 'English',
      lang: 'en-US',
      title: 'TransFrame 2',
      description: 'Screenshot, annotate, recognize and translate — in one keystroke, on macOS.',
      themeConfig: {
        nav: [
          { text: 'Guide', link: '/guide/getting-started', activeMatch: '^/guide/' },
          { text: 'Shortcuts', link: '/guide/shortcuts' },
          { text: 'Changelog', link: '/changelog' },
          { text: 'Download', link: releases }
        ],
        sidebar: enSidebar,
        outline: { level: [2, 3], label: 'On this page' },
        docFooter: { prev: 'Previous page', next: 'Next page' },
        returnToTopLabel: 'Return to top',
        sidebarMenuLabel: 'Menu',
        darkModeSwitchLabel: 'Appearance',
        footer: {
          message: 'Released under the MIT License.',
          copyright: 'Copyright © 2026 TransFrame 2 contributors'
        }
      }
    },
    'zh-CN': {
      label: '简体中文',
      lang: 'zh-CN',
      link: '/zh-CN/',
      title: 'TransFrame 2',
      description: '在 macOS 上一键截图、标注、识别与翻译。',
      themeConfig: {
        nav: [
          { text: '指南', link: '/zh-CN/guide/getting-started', activeMatch: '^/zh-CN/guide/' },
          { text: '快捷键', link: '/zh-CN/guide/shortcuts' },
          { text: '更新日志', link: '/zh-CN/changelog' },
          { text: '下载', link: releases }
        ],
        sidebar: zhSidebar,
        outline: { level: [2, 3], label: '本页目录' },
        docFooter: { prev: '上一页', next: '下一页' },
        returnToTopLabel: '返回顶部',
        sidebarMenuLabel: '菜单',
        darkModeSwitchLabel: '外观',
        footer: {
          message: '基于 MIT 许可证发布。',
          copyright: 'Copyright © 2026 TransFrame 2 contributors'
        }
      }
    }
  },
  themeConfig: {
    search: { provider: 'local' },
    socialLinks: [{ icon: 'github', link: repo }]
  }
})
