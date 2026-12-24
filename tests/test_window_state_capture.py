from pathlib import Path
import sys
import unittest
from unittest.mock import patch
sys.path.insert(0, str(Path(__file__).resolve().parents[1] / 'tools'))
import odebug_window_state_capture as capture
from odebug_re_run import command_reply_is_error

class WindowStateCaptureTests(unittest.TestCase):
    def receipt(self):
        return {'format':capture.FORMAT,'profile':'tojb','scope':'attached-original-hosts-v1','PID':42,'mainThread':True,'status':'ok',
                'truncated':False,'errors':[],'originalImage':{'basename':'TrollOpenJB.dylib','uuid':next(iter(capture.PINNED_UUIDS))},
                'budgets':{'depth':16,'nodes':4096,'windows':64},'counts':{'windows':1,'nodes':1,'samples':0,'enumeratedWindows':1},'windows':[{'present':True,'identity':'0x1','class':'SBRootSceneWindow'}],'samples':[]}
    def test_empty_samples_with_known_host_do_not_claim_a_floating_window(self):
        self.assertEqual(capture.validate_receipt(self.receipt(),42)['samples'],[])
    def test_context_identity_and_incomplete_capture_are_rejected(self):
        for key,value in [('PID',43),('PID',True),('mainThread',False),('truncated',True),('status','partial'),('errors',[{'status':'exception'}])]:
            with self.subTest(key=key):
                receipt=self.receipt();receipt[key]=value
                with self.assertRaises(ValueError):capture.validate_receipt(receipt,42)
        receipt=self.receipt();receipt['originalImage']['uuid']='wrong'
        with self.assertRaises(ValueError):capture.validate_receipt(receipt,42)
    def test_budget_and_count_mismatch_are_rejected(self):
        for key,value in [('nodes',4097),('windows',65),('depth',17),('depth',False)]:
            with self.subTest(key=key):
                receipt=self.receipt();receipt['budgets'][key]=value
                with self.assertRaises(ValueError):capture.validate_receipt(receipt,42)
        receipt=self.receipt();receipt['counts']['samples']=1
        with self.assertRaises(ValueError):capture.validate_receipt(receipt,42)
    def test_field_failure_never_becomes_complete_evidence(self):
        receipt=self.receipt();receipt['samples']=[{'status':'sampled','mainThread':True,'fields':{},'getters':{'scene':{'status':'ownerMismatch'}}}];receipt['counts']['samples']=1
        with self.assertRaises(ValueError):capture.validate_receipt(receipt,42)
        receipt['samples'][0]['getters']={};receipt['samples'][0]['fields']={'frame':{'status':'nonFinite'}}
        with self.assertRaises(ValueError):capture.validate_receipt(receipt,42)
    def test_missing_fixed_fields_are_rejected(self):
        receipt=self.receipt();receipt['counts'].update({'samples':1,'nodes':1})
        receipt['samples']=[{'status':'sampled','mainThread':True,'fields':{},'getters':{}}]
        with self.assertRaises(ValueError):capture.validate_receipt(receipt,42)
    def test_runner_rejects_native_timeout_instead_of_counting_json_as_success(self):
        for command in ('!re ui TOJBClass012','!vc top','!re windowstate tojb'):
            self.assertTrue(command_reply_is_error(command, '{"status":"timeout"}'))
            self.assertTrue(command_reply_is_error(command, '{"status":"partial"}'))
        self.assertFalse(command_reply_is_error('!cat /tmp/result', '{"status":"timeout"}'))
    def test_action_refusal_and_unknown_are_not_success(self):
        import json
        for status in ('unknown','entryMismatch','unsupportedArchitecture','typeMismatch','invalidAction','missing'):
            self.assertTrue(command_reply_is_error('!re windowaction tojb toggle-multiscreen',json.dumps({'status':status})))
        self.assertFalse(command_reply_is_error('!re windowaction tojb toggle-multiscreen',json.dumps({'format':'odebug-window-action-v1','status':'invoked','actionMayHaveRun':True,'mainThread':True})))
    def test_realistic_complete_sample_and_boolean_schema(self):
        receipt=self.receipt();receipt['counts'].update({'samples':1,'nodes':2})
        fields={'frame':[0.,0.,1.,1.],'bounds':[0.,0.,1.,1.],'center':[0.,0.],'transform':[1.,0.,0.,1.,0.,0.],'hidden':False,'alpha':[1.],'interaction':True,'parent':{},'window':{}}
        getters={name:{'status':'ok','owner':'TrollOpenJB.dylib','argumentCount':2,'value':False} for name in capture.GETTER_FIELDS}
        getters['bundleID']['value']='com.apple.mobilenotes';getters['visualScale']['value']=.62
        for name in ('scene','pipSceneHandle','sceneViewController','hostView'):getters[name]['value']={'present':True,'class':'Opaque','identity':'0x2'}
        getters['sceneID']['value']={'present':True};getters['pendingFullscreenLaunchBundleID']['value']={'present':False,'translation':False}
        receipt['samples']=[{'status':'sampled','mainThread':True,'fields':fields,'getters':getters}]
        self.assertEqual(capture.validate_receipt(receipt,42)['counts']['samples'],1)
        getters['sceneID']['value']['present']=1
        with self.assertRaises(ValueError):capture.validate_receipt(receipt,42)
    def test_capture_is_one_read_only_request_with_no_retry(self):
        with patch.object(capture,'send_command',return_value='denied') as sender:
            with self.assertRaises(ValueError):capture.capture(14324,'fixture-only',42)
        self.assertEqual(sender.call_count,1)
        self.assertEqual(sender.call_args.args[3],'!re windowstate tojb')
        self.assertEqual(sender.call_args.kwargs['retry_seconds'],0)
if __name__=='__main__':unittest.main()
