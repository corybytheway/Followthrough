// Created by Cory McCabe
import { nativeStoreRoute } from '@/lib/native-store';
import { POST as handlePOST } from '../../capture/route';
export const POST = nativeStoreRoute(handlePOST);
