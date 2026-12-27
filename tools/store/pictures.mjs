// Puts a line of text above the screenshots of `.github/workflows/screenshots.yml`, in the size the App Store asks for.
// node tools/store/pictures.mjs <folder with the screenshots> <folder for the results>
import {createRequire} from 'node:module';
import {mkdirSync,readFileSync} from 'node:fs';
import {join} from 'node:path';

const {chromium}=createRequire(import.meta.url)('playwright');
const [from,to]=process.argv.slice(2);
if(!from||!to)throw new Error('Give the folder with the screenshots and the folder for the results.');
const pictures=[
 ['light-journal','Just talk','Your iPhone writes it down','#f4e3d3','#33241c'],
 ['light-piece','See what grows','Short pieces from your own words','#dbe7df','#1f3029'],
 ['dark-slides','Swipe through a thought','Quote cards and stories in pictures','#3a1d2b','#fbeadb'],
 ['light-discover','Find what’s missing','Reads that fill a gap or argue back','#dfe3f3','#20263f'],
];
mkdirSync(to,{recursive:true});
const browser=await chromium.launch(),page=await browser.newPage({viewport:{width:1320,height:2868}});
for(const [i,[name,line,small,back,ink]] of pictures.entries()){
 const shot=readFileSync(join(from,name+'.png')).toString('base64');
 await page.setContent(`<style>
  body{margin:0;width:1320px;height:2868px;overflow:hidden;background:${back};color:${ink};text-align:center;font-family:Georgia,'Liberation Serif',serif}
  h1{margin:170px 60px 0;font-size:126px;line-height:1.05;font-weight:500;letter-spacing:-2px}
  p{margin:36px 60px 0;font:52px/1.3 -apple-system,'Inter','Liberation Sans',sans-serif;opacity:.75}
  div{position:absolute;left:130px;top:590px;width:1060px;padding:16px;box-sizing:border-box;border-radius:150px;background:#111;box-shadow:0 50px 110px #0005}
  img{display:block;width:100%;border-radius:136px}
 </style><h1>${line}</h1><p>${small}</p><div><img src="data:image/png;base64,${shot}"></div>`);
 await page.locator('img').evaluate(e=>e.decode());
 // JPEG, because the App Store refuses pictures with a transparency channel.
 await page.screenshot({path:join(to,`${i+1}-${name.split('-')[1]}.jpg`),type:'jpeg',quality:94});
}
await browser.close();
