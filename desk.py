import http.client, json, uuid, re, queue, threading, webbrowser, subprocess, shutil, tempfile, os, sys
from pathlib import Path
import tkinter as tk
from tkinter import ttk, filedialog, messagebox, simpledialog

HOST='192.168.5.27'
CURAEENGINE = '/Applications/Elegoo Cura.app/Contents/MacOS/CuraEngine'
CURA_DEFS = '/Applications/Elegoo Cura.app/Contents/Resources/resources/definitions'
DEFAULTS = {
    'layer_height': '0.2',
    'infill': '20',
    'nozzle': '210',
    'bed': '60',
    'speed': '120',
    'nozzle_size': '0.4',
}
class Printer:
    def __init__(self, host=HOST, port=80):
        self.host,self.port,self.key=host,port,''
        self.pending=None

    def call(self,path,data=None,ctype='application/json'):
        c=http.client.HTTPConnection(self.host,self.port,timeout=5 if data is None else 60)
        headers={'Content-Type':ctype}
        if self.key: headers['X-Api-Key']=self.key
        try:
            c.request('GET' if data is None else 'POST',path,data,headers)
            r=c.getresponse()
            if r.status in (401,403): raise PermissionError('Moonraker needs a key. Select API key.')
            if not 200<=r.status<300: raise ValueError('Printer returned HTTP '+str(r.status)+' • Check Fluidd.')
            obj=json.loads(r.read(1000000))
            if 'error' in obj: raise ValueError(str(obj['error'])[:200])
            return obj.get('result',obj)
        finally: c.close()

    def status(self):
        s=self.call('/printer/objects/query?webhooks&print_stats&virtual_sdcard&extruder&heater_bed&idle_timeout')['status']
        return s
    def idle(self):
        s=self.status()
        if (s['webhooks']['state']!='ready' or s['print_stats']['state'] not in ('standby','complete','cancelled')
            or s['virtual_sdcard']['is_active'] is not False or s['idle_timeout']['state']=='Printing'):
            raise ValueError('Printer is busy or not ready. Check Fluidd.')
    def _slice_stl(self, p, settings):
        if not Path(CURAEENGINE).exists():
            raise ValueError('Slicer not found. Install Elegoo Cura or place CuraEngine at:\n'+CURAEENGINE)
        if not p.exists() or p.suffix.lower()!='.stl' or p.stat().st_size<=0 or p.stat().st_size>200000000:
            raise ValueError('Choose a valid .stl file under 200 MB.')
        # basic STL sanity
        head=p.read_bytes()[:4096]
        if b'\0' not in head and b'solid' not in head.lower():
            raise ValueError('File does not look like an STL.')
        lh=str(settings['layer_height']); inf=str(settings['infill'])
        noz=str(settings['nozzle']); bed=str(settings['bed']); spd=str(settings['speed']); nsz=str(settings['nozzle_size'])
        for k,v in [('Layer height',lh),('Infill %',inf),('Nozzle °C',noz),('Bed °C',bed),('Speed mm/s',spd),('Nozzle size',nsz)]:
            try: float(v)
            except: raise ValueError(k+' must be a number.')
        if not (0.08<=float(lh)<=0.4): raise ValueError('Layer height must be 0.08–0.4 mm for this profile.')
        if not (0<=float(inf)<=100): raise ValueError('Infill must be 0–100%.')
        if not (170<=float(noz)<=280): raise ValueError('Nozzle temp must be 170–280°C.')
        if not (20<=float(bed)<=100): raise ValueError('Bed temp must be 20–100°C.')
        if not (20<=float(spd)<=300): raise ValueError('Speed must be 20–300 mm/s.')
        out=Path(tempfile.gettempdir())/('neptune_'+uuid.uuid4().hex[:10]+'.gcode')
        start=(";Neptune Desk / Neptune 4 Pro\nM220 S100\nM221 S100\nM104 S140\nM190 S"+bed+"\nG90\nG28\nG1 Z10 F300\nG1 X67.5 Y0.5 F6000\nG1 Z0 F300\nM109 S"+noz+"\nG92 E0\nG1 X67.5 Y0.5 Z0.4 F300\nG1 X167.5 E30 F400\nG1 Z0.6 F120.0\nG1 X162.5 F3000\nG92 E0\n")
        endg="G91\nG1 E-2 F2700\nG1 E-8 X5 Y5 Z3 F3000\nG90\nG1 X10 Y220 F6000\nM106 S0\nM104 S0\nM140 S0\nM84 X Y E\n"
        defs=[str(Path(CURA_DEFS)/'fdmprinter.def.json')]
        cmd=[CURAEENGINE,'slice','-v']
        for d in defs: cmd+=['-j',d]
        cmd+=['-o',str(out),'-l',str(p)]
        # settings
        sargs={
            'machine_name':'ELEGOO NEPTUNE 4 PRO','machine_width':'235','machine_depth':'235','machine_height':'270',
            'machine_heated_bed':'true','machine_center_is_zero':'false','machine_gcode_flavor':'RepRap (Marlin/Sprinter)',
            'machine_nozzle_size':nsz,'material_diameter':'1.75','line_width':nsz,
            'layer_height':lh,'layer_height_0':lh,'infill_sparse_density':inf,
            'material_print_temperature':noz,'material_print_temperature_layer_0':noz,
            'material_bed_temperature':bed,'material_bed_temperature_layer_0':bed,
            'speed_print':spd,'speed_infill':spd,'speed_wall':str(min(float(spd),120)),'speed_travel':str(max(float(spd),120)),
            'retraction_enable':'true','retraction_amount':'0.8','retraction_speed':'40',
            'adhesion_type':'skirt','skirt_line_count':'2',
            'cool_fan_enabled':'true','cool_fan_speed':'100',
            'support_enable':'false','mesh_position_x':'0','mesh_position_y':'0','mesh_position_z':'0',
            'machine_start_gcode':start,'machine_end_gcode':endg,
        }
        for k,v in sargs.items(): cmd+=['-s',f'{k}={v}']
        r=subprocess.run(cmd,capture_output=True,text=True,timeout=300)
        if r.returncode!=0 or not out.exists() or out.stat().st_size<100:
            err=(r.stderr or r.stdout or 'unknown error')[-600:]
            raise ValueError('Slicing failed. Check the STL and settings.\n'+err)
        data=out.read_bytes()
        # sanity
        if b'G28' not in data or not re.search(rb'(?im)^\s*G0?[01]\s',data):
            out.unlink(missing_ok=True)
            raise ValueError('Sliced output looked invalid. Not uploaded.')
        return out,data

    def upload(self,p,settings=None):
        self.pending=None
        settings=settings or DEFAULTS
        suf=p.suffix.lower()
        if suf=='.stl':
            tmp,data=self._slice_stl(p,settings)
            try:
                name=re.sub('[^A-Za-z0-9_-]','_',p.stem)[:45]+'_N4P_'+uuid.uuid4().hex[:8]+'.gcode'
                return self._upload_bytes(name,data,source='STL sliced for Neptune 4 Pro')
            finally:
                try: tmp.unlink()
                except: pass
        if suf!='.gcode' or not 0<p.stat().st_size<=100000000:
            raise ValueError('Choose a .stl or .gcode file (G-code under 100 MB).')
        data=p.read_bytes()
        head=(p.name.encode()+b'\n'+data[:16384]).lower()
        if b'\0' in data or b'mk3s' in head or not re.search(rb'(?im)^\s*G0?[01]\s',data):
            raise ValueError('Unsupported file or MK3S profile. Slice the STL again for Neptune 4 Pro.')
        name=re.sub('[^A-Za-z0-9_-]','_',p.stem)[:50]+'_'+uuid.uuid4().hex[:10]+'.gcode'
        return self._upload_bytes(name,data,source='G-code')

    def _upload_bytes(self,name,data,source='file'):
        self.idle()
        b=uuid.uuid4().hex
        body=(f'--{b}\r\nContent-Disposition: form-data; name="root"\r\n\r\ngcodes\r\n'
              f'--{b}\r\nContent-Disposition: form-data; name="file"; filename=\"{name}\"\r\n'
              'Content-Type: application/octet-stream\r\n\r\n').encode()+data+f'\r\n--{b}--\r\n'.encode()
        result=self.call('/server/files/upload',body,'multipart/form-data; boundary='+b)
        item=result['item']
        if item['path']!=name or item['root']!='gcodes' or item['size']!=len(data) or result.get('print_started') or result.get('print_queued'):
            raise ValueError('Unexpected upload result. Check Fluidd before continuing.')
        self.pending=name
        return 'Uploaded only ('+source+'): '+name
    def start(self,name):
        if not name or name!=self.pending: raise ValueError('Upload a new file first.')
        self.idle()
        self.pending=None
        if self.call('/printer/print/start?filename='+name,b'{}')!='ok':
            raise ValueError('Check job status in Fluidd.')
        return 'Start accepted. Watch the first layer.'
    def control(self,action,filename):
        s=self.status()['print_stats']
        if not filename or s['filename']!=filename or s['state'] not in {'pause':['printing'],'resume':['paused'],'cancel':['paused','printing']}[action]:
            raise ValueError('Job changed. Check status.')
        if self.call('/printer/print/'+action,b'{}')!='ok': raise ValueError('Check Fluidd.')
        return action.capitalize()+' accepted.'

def main():
    win=tk.Tk()
    win.title('Neptune Desk')
    win.configure(bg='#102639')
    box=tk.Frame(win,bg='#102639',padx=28,pady=24)
    box.pack(fill='both',expand=True)
    def label(t,size=14,color='#ffffff'):
        w=tk.Label(box,text=t,bg='#102639',fg=color,font=('Helvetica',size),anchor='w',justify='left',wraplength=560)
        w.pack(fill='x',pady=5)
        return w
    label('LOCAL  /  '+HOST,12,'#71dfcf')
    label('Neptune 4 Pro',26)
    state=label('Connecting…',18)
    temp=label('No temperature data')
    job=label('—',13)
    progress=ttk.Progressbar(box,length=560,maximum=100)
    progress.pack(fill='x',pady=12)
    msg=label('Select an STL to auto-slice for Neptune 4 Pro, or a ready G-code. Bench models only.',13,'#ffda93')
    # slicer settings
    settings={}
    sf=tk.LabelFrame(box,text=' STL slicer settings (Neptune 4 Pro) ',bg='#102639',fg='#b1cbd9',font=('Helvetica',11),padx=8,pady=6)
    sf.pack(fill='x',pady=6)
    fields=[('Layer mm','layer_height'),('Infill %','infill'),('Nozzle °C','nozzle'),('Bed °C','bed'),('Speed','speed'),('Nozzle mm','nozzle_size')]
    for i,(lab,key) in enumerate(fields):
        r,c=divmod(i,3)
        tk.Label(sf,text=lab,bg='#102639',fg='#d6e6f2',font=('Helvetica',11)).grid(row=r*2,column=c,sticky='w',padx=6)
        v=tk.StringVar(value=DEFAULTS[key])
        settings[key]=v
        e=ttk.Entry(sf,textvariable=v,width=10)
        e.grid(row=r*2+1,column=c,sticky='we',padx=6,pady=(0,4))
        sf.grid_columnconfigure(c,weight=1)
    pr=Printer()
    q=queue.Queue()
    busy=False
    current=''
    dialog=False
    def run(fn,poll=False):
        nonlocal busy
        if busy: return
        busy=True
        def work():
            try: q.put((poll,fn(),None))
            except Exception as e: q.put((poll,None,str(e)))
        threading.Thread(target=work,daemon=True).start()
    def check():
        run(pr.status,True)
    def offer_start(n):
        nonlocal dialog
        if busy or dialog: return
        if pr.pending != n: return
        dialog=True
        try:
            if messagebox.askyesno('Start print now?', f'File staged on printer:\n{n}\n\nStart heating and printing now?\n\nOnly YES if the bed is clear, the preview/profile is correct, and you are at the printer.', default='no'):
                run(lambda: pr.start(n))
        finally:
            dialog=False

    def receive():
        nonlocal busy,current
        try: poll,res,err=q.get_nowait()
        except queue.Empty:
            win.after(100,receive)
            return
        busy=False
        if err is not None:
            state.config(text='Status unavailable' if poll else 'Check Fluidd before retrying')
            temp.config(text=err[:220])
            job.config(text='—')
            progress['value']=0
            current=''
            if not poll: msg.config(text='Request failed or outcome unknown: '+err[:220])
        elif poll:
            ps=res.get('print_stats',{})
            current=ps.get('filename','')
            state.config(text=res.get('webhooks',{}).get('state','?').upper()+'   /   '+ps.get('state','?'))
            def heat(k):
                h=res.get(k,{})
                return str(h.get('temperature','—'))+' / '+str(h.get('target','—'))+' °C'
            temp.config(text='Nozzle  '+heat('extruder')+'     Bed  '+heat('heater_bed'))
            job.config(text=current or 'No file loaded')
            progress['value']=100*(res.get('virtual_sdcard',{}).get('progress') or 0)
        else:
            msg.config(text=res)
            # after successful upload, offer to start (confirmation required)
            if isinstance(res,str) and res.startswith('Uploaded only') and pr.pending:
                win.after(50, lambda n=pr.pending: offer_start(n))
        win.after(100,receive)
    def tick():
        if not dialog: check()
        win.after(3000,tick)
    def get_settings():
        return {k:v.get().strip() for k,v in settings.items()}
    def upload():
        p=filedialog.askopenfilename(title='Select STL or G-code',filetypes=[('3D print files','*.stl *.gcode'),('STL','*.stl'),('G-code','*.gcode')])
        if not p: return
        path=Path(p)
        if path.suffix.lower()=='.stl':
            msg.config(text='Slicing STL for Neptune 4 Pro… this can take a minute.')
            s=get_settings()
            run(lambda: pr.upload(path,s))
        else:
            run(lambda: pr.upload(path))
    def start():
        n=pr.pending
        if not n: messagebox.showinfo('No staged file','Choose Upload first.'); return
        if messagebox.askyesno('Start physical print?',f'{HOST}\n{n}\n\nI verified the Neptune 4 Pro profile/preview. The plate is clear and I am at the printer. Start heating and printing?',default='no'):
            run(lambda:pr.start(n))
    def control(a):
        n=current
        if messagebox.askyesno(a.title(),a.title()+' this job?\n'+n,default='no'):
            run(lambda:pr.control(a,n))
    def key():
        k=simpledialog.askstring('Moonraker','Optional key for this session only. Use a trusted LAN (HTTP).',show='*')
        if k is not None: pr.key=k.strip(); check()
    def row(items):
        f=tk.Frame(box,bg='#102639')
        f.pack(fill='x',pady=4)
        for title,fn in items:
            def dispatch(action=fn):
                nonlocal dialog
                if busy or dialog: win.bell(); return
                dialog=True
                try: action()
                finally: dialog=False
            ttk.Button(f,text=title,command=dispatch).pack(side='left',expand=True,fill='x')
    row([('1   Load STL / G-code',upload),('2   Review & start',start)])
    row([(a.title(),lambda a=a:control(a)) for a in ('pause','resume','cancel')])
    row([('Refresh',check),('API key',key)])
    ttk.Button(box,text='Open Fluidd',command=lambda:webbrowser.open('http://'+HOST+'/#/')).pack(fill='x',pady=5)
    label('Refreshes every 3 seconds. Closing this window does not stop a print.',12,'#b1cbd9')
    receive(); tick(); win.mainloop()
if __name__=='__main__': main()
