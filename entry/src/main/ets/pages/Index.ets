import { router } from '@kit.ArkUI';

@Entry
@Component
struct Index {
  router = this.getUIContext().getRouter()

  build() {
    Scroll() {
      Column() {
        Row() {
          Button('PDF阅读器').fontSize(16).layoutWeight(1)
            .onClick(() => {
              this.router.pushUrl({ url: 'pages/PdfReaderPage' })
            })
          Button('PDF管理器').fontSize(16).layoutWeight(1)
            .onClick(() => {
              this.router.pushUrl({ url: 'pages/PdfManagerPage' })
            })
        }.padding({top: 3, bottom: 3})

        Row() {
          Button('EPUB阅读器').fontSize(16).layoutWeight(1)
            .onClick(() => {
              this.router.pushUrl({ url: 'pages/EpubReaderPage' })
            })
        }.padding({top: 3, bottom: 3})

        Row() {
          Button('MOBI阅读器').fontSize(16).layoutWeight(1)
            .onClick(() => {
              this.router.pushUrl({ url: 'pages/MobiReaderPage' })
            })
          Button('AZW3阅读器').fontSize(16).layoutWeight(1)
            .onClick(() => {
              this.router.pushUrl({ url: 'pages/Azw3ReaderPage' })
            })
        }.padding({top: 3, bottom: 3})

        Row() {
          Button('CAJ阅读器').fontSize(16).layoutWeight(1)
            .onClick(() => {
              this.router.pushUrl({ url: 'pages/CajReaderPage' })
            })
          Button('DJVU阅读器').fontSize(16).layoutWeight(1)
            .onClick(() => {
              this.router.pushUrl({ url: 'pages/DjvuReaderPage' })
            })
        }.padding({top: 3, bottom: 3})

        Row() {
          Button('MD阅读器').fontSize(16).layoutWeight(1)
            .onClick(() => {
              this.router.pushUrl({ url: 'pages/MdReaderPage' })
            })
        }.padding({top: 3, bottom: 3})

        Row() {
          Button('FB2/FB3阅读器').fontSize(16).layoutWeight(1)
            .onClick(() => {
              this.router.pushUrl({ url: 'pages/Fb2ReaderPage' })
            })
          Button('UMD阅读器').fontSize(16).layoutWeight(1)
            .onClick(() => {
              this.router.pushUrl({ url: 'pages/UmdReaderPage' })
            })
        }.padding({top: 3, bottom: 3})

        Row() {
          Button('DOCX阅读器').fontSize(16).layoutWeight(1)
            .onClick(() => {
              this.router.pushUrl({ url: 'pages/DocxReaderPage' })
            })
          Button('XLSX阅读器').fontSize(16).layoutWeight(1)
            .onClick(() => {
              this.router.pushUrl({ url: 'pages/XlsxReaderPage' })
            })
        }.padding({top: 3, bottom: 3})

        Row() {
          Button('PPTX阅读器').fontSize(16).layoutWeight(1)
            .onClick(() => {
              this.router.pushUrl({ url: 'pages/PptxReaderPage' })
            })
          Button('VSDX阅读器').fontSize(16).layoutWeight(1)
            .onClick(() => {
              this.router.pushUrl({ url: 'pages/VsdxReaderPage' })
            })
        }.padding({top: 3, bottom: 3})

        Row() {
          Button('RTF阅读器').fontSize(16).layoutWeight(1)
            .onClick(() => {
              this.router.pushUrl({ url: 'pages/RtfReaderPage' })
            })
          Button('ODT阅读器').fontSize(16).layoutWeight(1)
            .onClick(() => {
              this.router.pushUrl({ url: 'pages/OdtReaderPage' })
            })
        }.padding({top: 3, bottom: 3})

        Row() {
          Button('CHM阅读器').fontSize(16).layoutWeight(1)
            .onClick(() => {
              this.router.pushUrl({ url: 'pages/ChmReaderPage' })
            })
          Button('MHT阅读器').fontSize(16).layoutWeight(1)
            .onClick(() => {
              this.router.pushUrl({ url: 'pages/MhtReaderPage' })
            })
        }.padding({top: 3, bottom: 3})

        Row() {
          Button('OFD阅读器').fontSize(16).layoutWeight(1)
            .onClick(() => {
              this.router.pushUrl({ url: 'pages/OfdReaderPage' })
            })
        }.padding({top: 3, bottom: 3})

        Row() {
          Button('XML阅读器(发票/火车票/飞机票)').fontSize(16).layoutWeight(1)
            .onClick(() => {
              this.router.pushUrl({ url: 'pages/XmlReaderPage' })
            })
        }.padding({top: 3, bottom: 3})

        Row() {
          Button('CBZ/CBR/CB7/CBT/CBA阅读器').fontSize(16).layoutWeight(1)
            .onClick(() => {
              this.router.pushUrl({ url: 'pages/CbzReaderPage' })
            })
        }.padding({top: 3, bottom: 3})

        Row() {
          Button('XPS/OXPS阅读器').fontSize(16).layoutWeight(1)
            .onClick(() => {
              this.router.pushUrl({ url: 'pages/XpsReaderPage' })
            })
          Button('CEB/CEBX阅读器').fontSize(16).layoutWeight(1)
            .onClick(() => {
              this.router.pushUrl({ url: 'pages/CebReaderPage' })
            })
        }.padding({top: 3, bottom: 3})

        Row() {
          Button('MPP阅读器').fontSize(16).layoutWeight(1)
            .onClick(() => {
              this.router.pushUrl({ url: 'pages/MppReaderPage' })
            })
          Button('HWPX阅读器').fontSize(16).layoutWeight(1)
            .onClick(() => {
              this.router.pushUrl({ url: 'pages/HwpxReaderPage' })
            })
        }.padding({top: 3, bottom: 3})

        Row() {
          Button('MMAP阅读器').fontSize(16).layoutWeight(1)
            .onClick(() => {
              this.router.pushUrl({ url: 'pages/MmapReaderPage' })
            })
          Button('XMIND阅读器').fontSize(16).layoutWeight(1)
            .onClick(() => {
              this.router.pushUrl({ url: 'pages/XmindReaderPage' })
            })
        }.padding({top: 3, bottom: 3})

        Row() {
          Button('EML/MSG/EMLX/MBOX阅读器').fontSize(16).layoutWeight(1)
            .onClick(() => {
              this.router.pushUrl({ url: 'pages/MailReaderPage' })
            })
        }.padding({top: 3, bottom: 3})

        Row() {
          Button('PDB阅读器').fontSize(16).layoutWeight(1)
            .onClick(() => {
              this.router.pushUrl({ url: 'pages/PdbReaderPage' })
            })
          Button('PRC阅读器').fontSize(16).layoutWeight(1)
            .onClick(() => {
              this.router.pushUrl({ url: 'pages/PrcReaderPage' })
            })
        }.padding({top: 3, bottom: 3})

        Row() {
          Button('LIT阅读器').fontSize(16).layoutWeight(1)
            .onClick(() => {
              this.router.pushUrl({ url: 'pages/LitReaderPage' })
            })
          Button('LRF阅读器').fontSize(16).layoutWeight(1)
            .onClick(() => {
              this.router.pushUrl({ url: 'pages/LrfReaderPage' })
            })
        }.padding({top: 3, bottom: 3})

        Row() {
          Button('TCR阅读器').fontSize(16).layoutWeight(1)
            .onClick(() => {
              this.router.pushUrl({ url: 'pages/TcrReaderPage' })
            })
          Button('PML阅读器').fontSize(16).layoutWeight(1)
            .onClick(() => {
              this.router.pushUrl({ url: 'pages/PmlReaderPage' })
            })
        }.padding({top: 3, bottom: 3})

        Row() {
          Button('PDG/PDZ阅读器').fontSize(16).layoutWeight(1)
            .onClick(() => {
              this.router.pushUrl({ url: 'pages/PdgReaderPage' })
            })
        }.padding({top: 3, bottom: 3})

        Row() {
          Button('KTX阅读器').fontSize(16).layoutWeight(1)
            .onClick(() => {
              this.router.pushUrl({ url: 'pages/KfxReaderPage' })
            })
        }.padding({top: 3, bottom: 3})

        Row() {
          Button('RB阅读器').fontSize(16).layoutWeight(1)
            .onClick(() => {
              this.router.pushUrl({ url: 'pages/RbReaderPage' })
            })
          Button('SNB阅读器').fontSize(16).layoutWeight(1)
            .onClick(() => {
              this.router.pushUrl({ url: 'pages/SnbReaderPage' })
            })
        }.padding({top: 3, bottom: 3})

        Row() {
          Button('IMP阅读器').fontSize(16).layoutWeight(1)
            .onClick(() => {
              this.router.pushUrl({ url: 'pages/ImpReaderPage' })
            })
        }.padding({top: 3, bottom: 3})

      }
      .width('100%')
    }
    .scrollable(ScrollDirection.Vertical) // 滚动方向
  }
}